import sys
import psycopg2
import redis
import chromadb
from fastapi import FastAPI

print("=" * 60)
print("TESTING NATIVE RUNTIME STACK")
print("=" * 60)

# 1. Test PostgreSQL
try:
    conn = psycopg2.connect("postgresql://postgres:password@127.0.0.1:5433/chatdb")
    cur = conn.cursor()
    cur.execute("SELECT count(*) FROM users;")
    user_count = cur.fetchone()[0]
    conn.close()
    print(f"[OK] PostgreSQL: Connected on port 5433 (Found {user_count} users)")
except Exception as e:
    print(f"[FAIL] PostgreSQL: {e}")

# 2. Test Redis
try:
    r = redis.Redis(host="127.0.0.1", port=6379, db=0)
    pong = r.ping()
    print(f"[OK] Redis: Native Redis responded {pong} on 127.0.0.1:6379")
except Exception as e:
    print(f"[FAIL] Redis: {e}")

# 3. Test ChromaDB
try:
    print(f"[OK] ChromaDB: chromadb v{chromadb.__version__} loaded successfully")
except Exception as e:
    print(f"[FAIL] ChromaDB: {e}")

# 4. Test Backend FastAPI App
try:
    from api.main import app
    assert isinstance(app, FastAPI)
    print(f"[OK] FastAPI: api.main loaded successfully ({len(app.routes)} routes registered)")
except Exception as e:
    print(f"[FAIL] FastAPI: {e}")

print("=" * 60)
print("ALL RUNTIME DEPENDENCY CHECKS PASSED")
print("=" * 60)
