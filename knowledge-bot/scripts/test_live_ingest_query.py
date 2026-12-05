import os
import sys
import time
import requests
from pathlib import Path
from dotenv import load_dotenv

# Add project root to sys.path
_project_root = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(_project_root))

# Load .env.production when running against native systemd services so JWT_SECRET_KEY matches
if (_project_root / ".env.production").exists():
    load_dotenv(_project_root / ".env.production", override=True)

from src.database import SessionLocal
from src.models import User
from src.auth import create_user_token

BASE_URL = "http://127.0.0.1:8000"

def main():
    print("=" * 60)
    print("LIVE PIPELINE VERIFICATION ON NATIVE SYSTEMD STACK")
    print("=" * 60)

    # 1. Get Admin User and Mint JWT
    print("\n[Step 1] Minting authenticated test JWT for admin...")
    with SessionLocal() as db:
        admin_user = db.query(User).filter(User.username == "admin").first()
        if not admin_user:
            raise RuntimeError("Admin user not found in database")
        token = create_user_token(admin_user)
    
    headers = {"Authorization": f"Bearer {token}"}
    print(f"  └── Authenticated as '{admin_user.username}' (tenant_id={admin_user.tenant_id})")

    # 2. Check Backend Readiness
    print("\n[Step 2] Checking /ready endpoint...")
    resp = requests.get(f"{BASE_URL}/ready", timeout=5)
    assert resp.status_code == 200, f"Readiness check failed: {resp.text}"
    ready_data = resp.json()
    print(f"  └── Status: {ready_data['status']}")
    for comp, details in ready_data.get("checks", {}).items():
        print(f"      • {comp}: {details.get('status')} (latency: {details.get('latency_ms', 'N/A')}ms)")

    # 3. Test File Upload & Celery Ingestion
    test_filename = "test_native_pipeline.txt"
    test_content = (
        "AlphaLabs Knowledge Base Native Migration Verification.\n"
        "The project has migrated from Docker to native Ubuntu Systemd services.\n"
        "Storage is managed by local MinIO S3 and embeddings by local ChromaDB.\n"
        "Celery background workers process documents asynchronously with high throughput."
    )
    
    print(f"\n[Step 3] Uploading test document '{test_filename}'...")
    files = {"file": (test_filename, test_content.encode("utf-8"), "text/plain")}
    t_start = time.perf_counter()
    upload_resp = requests.post(f"{BASE_URL}/upload", headers=headers, files=files, timeout=10)
    assert upload_resp.status_code == 200, f"Upload failed: {upload_resp.text}"
    upload_data = upload_resp.json()
    task_id = upload_data["task_id"]
    print(f"  └── Upload queued successfully! Celery Task ID: {task_id}")

    # 4. Poll Task Status
    print("\n[Step 4] Polling Celery background worker completion...")
    completed = False
    task_status = None
    for attempt in range(20):
        time.sleep(0.5)
        poll_resp = requests.get(f"{BASE_URL}/tasks/{task_id}", headers=headers, timeout=5)
        if poll_resp.status_code == 200:
            task_status = poll_resp.json()
            status = task_status.get("status")
            ready = task_status.get("ready")
            successful = task_status.get("successful")
            elapsed = round(time.perf_counter() - t_start, 2)
            print(f"  └── [{elapsed}s] State: {status}, Ready: {ready}, Successful: {successful}")
            if ready:
                completed = True
                break
        else:
            print(f"  └── Poll HTTP {poll_resp.status_code}: {poll_resp.text}")

    assert completed, f"Celery task timed out! Last status: {task_status}"
    assert task_status.get("successful"), f"Celery task failed! Info: {task_status}"
    total_ingest_time = round(time.perf_counter() - t_start, 2)
    print(f"  ✅ Document indexed in {total_ingest_time}s without lag or crash!")

    # 5. Create Session & Query Bot
    print("\n[Step 5] Testing Chat Query with SSE stream...")
    session_id = None
    try:
        session_resp = requests.post(f"{BASE_URL}/sessions", headers=headers, timeout=5)
        assert session_resp.status_code == 200, f"Session create failed: {session_resp.text}"
        session_id = session_resp.json()["id"]

        query_payload = {
            "query": "Where has the project migrated to?",
            "session_id": session_id
        }
        t_query_start = time.perf_counter()
        query_resp = requests.post(f"{BASE_URL}/query", headers=headers, json=query_payload, stream=True, timeout=15)
        assert query_resp.status_code == 200, f"Query failed: {query_resp.text}"

        streamed_text = ""
        for chunk in query_resp.iter_content(chunk_size=128):
            if chunk:
                streamed_text += chunk.decode("utf-8", errors="replace")

        query_latency = round(time.perf_counter() - t_query_start, 2)
        print(f"  └── SSE Response received in {query_latency}s:")
        print(f"      \"{streamed_text[:200]}...\"")
        assert len(streamed_text) > 0, "Empty response from bot!"
    finally:
        # 6. Cleanup
        print("\n[Step 6] Cleaning up test artifacts...")
        del_doc_resp = requests.delete(f"{BASE_URL}/documents/{test_filename}?scope=personal", headers=headers, timeout=5)
        print(f"  └── Document delete: {del_doc_resp.status_code}")
        if session_id is not None:
            del_sess_resp = requests.delete(f"{BASE_URL}/sessions/{session_id}", headers=headers, timeout=5)
            print(f"  └── Session delete: {del_sess_resp.status_code}")

    print("\n" + "=" * 60)
    print(f"ALL LIVE END-TO-END VERIFICATIONS PASSED ({total_ingest_time}s ingest, {query_latency}s query)")
    print("=" * 60)

if __name__ == "__main__":
    main()
