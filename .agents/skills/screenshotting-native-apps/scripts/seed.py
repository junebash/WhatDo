#!/usr/bin/env python3
"""Fill a local whatdo-server with sample tasks and routines, through the proxy that signs requests in.

Usage: python3 seed.py [origin]   (default http://localhost:3001)
Seed a fresh database: running it twice adds every task again.
"""
import base64, datetime, hashlib, json, sys, urllib.error, urllib.parse, urllib.request

ORIGIN = sys.argv[1] if len(sys.argv) > 1 else "http://localhost:3001"
REDIRECT = "http://localhost:9/cb"


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def post(path, body, form=False, token=None):
    data = urllib.parse.urlencode(body).encode() if form else json.dumps(body).encode()
    headers = {"Content-Type": "application/x-www-form-urlencoded" if form else "application/json"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
        headers["Accept"] = "application/json, text/event-stream"
    request = urllib.request.Request(ORIGIN + path, data=data, headers=headers)
    try:
        response = urllib.request.build_opener(NoRedirect).open(request)
    except urllib.error.HTTPError as e:
        if e.code == 302:
            return e.headers["Location"]
        raise SystemExit(f"{path}: {e.code} {e.read().decode()}")
    return json.loads(response.read() or "null")


client = post("/register", {"client_name": "seed", "redirect_uris": [REDIRECT]})["client_id"]
verifier = "x" * 50
challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
location = post("/authorize", {"response_type": "code", "client_id": client, "redirect_uri": REDIRECT,
                               "code_challenge": challenge, "code_challenge_method": "S256"}, form=True)
code = urllib.parse.parse_qs(urllib.parse.urlparse(location).query)["code"][0]
token = post("/token", {"grant_type": "authorization_code", "code": code, "client_id": client,
                        "redirect_uri": REDIRECT, "code_verifier": verifier}, form=True)["access_token"]

calls = 0


def tool(name, **arguments):
    global calls
    calls += 1
    reply = post("/mcp", {"jsonrpc": "2.0", "id": calls, "method": "tools/call",
                          "params": {"name": name, "arguments": arguments}}, token=token)
    result = reply.get("result", {})
    text = "".join(c.get("text", "") for c in result.get("content", []))
    if "error" in reply or result.get("isError"):
        raise SystemExit(f"{name}: {reply.get('error') or text}")
    return text


day = lambda n: (datetime.date.today() + datetime.timedelta(days=n)).isoformat()
today = {"_tag": "Scheduled", "date": day(0)}

for title, context in [("Get rid of old cat tree", "home"), ("Call the dentist", "phone"),
                       ("Renew car registration", "computer"), ("Pick up dry cleaning", "errands"),
                       ("Water the plants", "home")]:
    tool("add_task", title=title, context=context, placement=today)
for title in ["Look into a standing desk", "Birthday gift for Sam", "Back up the photo library"]:
    tool("add_task", title=title)
tool("add_task", title="Plan the week", placement={"_tag": "Scheduled", "date": day(2)})
tool("log_routine", routine="Stretch", date=day(-3), create=True)
tool("log_routine", routine="Read", date=day(-1), create=True)
print(f"Seeded {ORIGIN} with {calls} calls.")
