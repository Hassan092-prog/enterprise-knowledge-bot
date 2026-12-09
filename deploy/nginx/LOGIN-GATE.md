# Login gate for knowledge.alphalabs.nurexia.co

A password prompt in front of the whole site, so nobody reaches the app (not even
its login page) without it. It lives in `knowledge.alphalabs.nurexia.co.conf` and
is **off** until you switch it on.

- **Use it with the WireGuard front door.** With Cloudflare Tunnel, use Cloudflare
  Access instead and leave this off.
- **How it works:** every page asks for the gate password (the browser's own
  pop-up). After a correct login nginx sets a secret cookie, `kb_gate`, and the
  API (`/api/`) only answers requests that carry it. The API can't use the password
  itself, because the app already sends its own login token in the same header.
- The cookie is renewed on every request and expires after 12 hours without use.
  If it expires, reloading the page brings it back.

All commands below run in the **server SSH window**, after the site config has
been installed in `/etc/nginx/sites-available/` for go-live.

## Switch it on

1. Install the `htpasswd` tool (once):
   ```bash
   sudo apt install apache2-utils
   ```
2. Create the folder for the gate files:
   ```bash
   sudo install -d -m 750 -o root -g www-data /etc/nginx/htpasswd
   ```
3. Create the password file. It asks for the password twice and doesn't show it.
   The username here is `hassan`; pick any.
   ```bash
   sudo htpasswd -B -c /etc/nginx/htpasswd/knowledge-bot hassan
   ```
   To add another person later, run it again **without** `-c` (with `-c` the
   file is replaced).
4. Create the secret cookie value. It is random and never printed:
   ```bash
   printf 'set $kb_gate_secret "%s";\n' "$(openssl rand -hex 32)" | sudo tee /etc/nginx/htpasswd/knowledge-bot-gate.conf > /dev/null
   ```
5. Lock both files down:
   ```bash
   sudo chown root:www-data /etc/nginx/htpasswd/knowledge-bot /etc/nginx/htpasswd/knowledge-bot-gate.conf
   sudo chmod 640 /etc/nginx/htpasswd/knowledge-bot /etc/nginx/htpasswd/knowledge-bot-gate.conf
   ```
6. In the installed site file, uncomment the **6 lines** marked for the gate:
   - the 4 lines at the end of the `LOGIN GATE` block (`auth_basic`,
     `auth_basic_user_file`, `include`, `add_header Set-Cookie`)
   - the 2 lines under `# LOGIN GATE:` inside `location /api/` (`auth_basic off;`
     and the `if ($cookie_kb_gate ...)` line)
7. Check and reload:
   ```bash
   sudo nginx -t && sudo systemctl reload nginx
   ```
8. Test it: open the site in a private browser window. You should get the password
   prompt first, then the app's own login, and chat should work normally.

## Day to day

- **Change a password:**
  ```bash
  sudo htpasswd -B /etc/nginx/htpasswd/knowledge-bot hassan
  ```
- **Remove a person:**
  ```bash
  sudo htpasswd -D /etc/nginx/htpasswd/knowledge-bot <name>
  ```
- **Log everyone out of the gate:** run step 4 again, then
  `sudo systemctl reload nginx`. Everyone enters the gate password again on their
  next page load.
- **Switch the gate off:** comment the 6 lines out again, then
  `sudo nginx -t && sudo systemctl reload nginx`.

## Limits to know

- The browser pop-up has no 2FA and no logout button. Closing the browser logs you
  out of the gate.
- Wrong passwords are slowed only by the site's per-IP rate limit.
- SAML single sign-on would need an exemption for `/api/auth/sso/saml/acs` (the
  identity provider's cross-site POST doesn't carry the cookie). OAuth sign-in
  (Google, GitHub, Microsoft) works with the gate on.
