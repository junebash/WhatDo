"""Run with python3 deploy/start.test.py; requires curl and a free port 3001."""

import os
from pathlib import Path
import signal
import subprocess
import tempfile
import time


def wait_for(predicate):
    deadline = time.monotonic() + 5
    while not predicate():
        assert time.monotonic() < deadline, "Timed out waiting for child"
        time.sleep(0.05)


with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    for name, body in {
        "server": """
from http.server import BaseHTTPRequestHandler, HTTPServer
class Health(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200 if Path('ready').exists() else 503)
        self.end_headers()
    def log_message(self, *args): pass
class Server(HTTPServer): allow_reuse_address = True
server = Server(('127.0.0.1', 3001), Health)
Path('listening').touch()
server.serve_forever()
""",
        "oauth2-proxy": """
assert Path('ready').exists(), 'Gateway started before backend readiness'
Path('gateway').touch()
while True: time.sleep(1)
""",
    }.items():
        executable = root / name
        executable.write_text(
            "#!/usr/bin/env python3\nimport os, time\nfrom pathlib import Path\n"
            f"Path('{name}.pid').write_text(str(os.getpid()))\n" + body
        )
        executable.chmod(0o755)

    env = {"PATH": f"{root}:{os.environ['PATH']}"}
    for key in ["DATABASE_URL", "OAUTH2_PROXY_CLIENT_ID",
                "OAUTH2_PROXY_CLIENT_SECRET", "OAUTH2_PROXY_COOKIE_SECRET"]:
        env[key] = "test"
    script = Path(__file__).resolve().with_name("start.sh")
    for scenario in ["readiness", "backend exit", "shutdown", "timeout"]:
        for marker in root.glob("*.pid"):
            marker.unlink()
        for name in ["ready", "listening", "gateway"]:
            (root / name).unlink(missing_ok=True)
        child = subprocess.Popen(["bash", str(script)], cwd=root, env=env)
        try:
            wait_for(lambda: (root / "listening").exists() or child.poll() is not None)
            assert child.poll() is None, "Backend failed to start"
            time.sleep(0.5)
            assert not (root / "gateway").exists(), "Gateway exposed an unready backend"
            if scenario == "readiness":
                (root / "ready").touch()
                wait_for(lambda: (root / "gateway").exists())
                os.kill(int((root / "server.pid").read_text()), signal.SIGTERM)
            elif scenario == "backend exit":
                os.kill(int((root / "server.pid").read_text()), signal.SIGTERM)
            elif scenario == "shutdown":
                child.terminate()
            status = child.wait(timeout=35 if scenario == "timeout" else 5)
            assert (status == 0) == (scenario == "shutdown"), status
            assert (root / "gateway").exists() == (scenario == "readiness")
            for pidfile in root.glob("*.pid"):
                assert not Path(f"/proc/{pidfile.read_text()}").exists(), "Leaked child"
            print(f"PASS: {scenario}", flush=True)
        finally:
            if child.poll() is None:
                child.terminate()
                child.wait(timeout=5)
