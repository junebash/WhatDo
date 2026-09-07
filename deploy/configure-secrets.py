"""Prompt locally; send OAuth credentials to Fly without shell history or files."""

import getpass
import secrets
import subprocess

client_id = input("GitHub OAuth Client ID: ").strip()
client_secret = getpass.getpass("GitHub OAuth Client secret (hidden): ").strip()
if not client_id or not client_secret or any(c in client_id + client_secret for c in "\r\n"):
    raise SystemExit("Both values are required and must be single lines.")

subprocess.run(
    ["fly", "secrets", "import", "--stage", "--app", "junebash-whatdo"],
    input=(
        f"OAUTH2_PROXY_CLIENT_ID={client_id}\n"
        f"OAUTH2_PROXY_CLIENT_SECRET={client_secret}\n"
        f"OAUTH2_PROXY_COOKIE_SECRET={secrets.token_urlsafe(32)}\n"
    ),
    text=True,
    check=True,
)
print("Secrets staged. Existing sessions will need to sign in again after deployment.")
