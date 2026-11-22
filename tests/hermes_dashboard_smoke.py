"""Run the pinned Hermes backend and installer-generated proxies on loopback only."""
import argparse
from contextlib import ExitStack, contextmanager
import http.client
import json
import os
from pathlib import Path
import secrets
import socket
import ssl
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from hermes_tls import tls


@contextmanager
def server(args, directory, env, label):
    with (directory / (label + ".log")).open("w", encoding="utf8") as log:
        child = subprocess.Popen(args, cwd=directory, env=env, stdout=log, stderr=log)
        try:
            yield child
        finally:
            child.terminate()
            child.wait(15)


def wait_for(probe, child, log):
    for _ in range(600):
        if child.poll() is not None:
            raise RuntimeError(log.read_text(encoding="utf8", errors="replace")[-1000:])
        try:
            value = probe()
            if value:
                return value
        except (OSError, ValueError):
            pass
        time.sleep(0.2)
    raise RuntimeError("Listener did not become ready")


def request(port, path, headers, context=None, body=None):
    connection = (http.client.HTTPSConnection("127.0.0.1", port, timeout=10, context=context)
                  if context else http.client.HTTPConnection("127.0.0.1", port, timeout=10))
    try:
        connection.request("POST" if body else "GET", path, body, headers)
        response = connection.getresponse()
        return response.status, response.getheaders(), response.read()
    finally:
        connection.close()


def run(args, work):
    worker = Path(__file__).resolve().parents[1] / "scripts" / "configure_agent_stack.ps1"
    static = work / "dist"
    static.mkdir()
    (static / "index.html").write_text("<html>fixture SPA</html>", encoding="utf8")
    tls(work, "192.0.2.55")
    password = secrets.token_urlsafe(32)
    env = dict(os.environ, HERMES_HOME=str(work / "profile"), HERMES_WEB_DIST=str(static),
               HERMES_DASHBOARD_BASIC_AUTH_USERNAME="fixture", HERMES_DASHBOARD_BASIC_AUTH_PASSWORD=password,
               HERMES_DASHBOARD_BASIC_AUTH_SECRET=secrets.token_hex(32), HERMES_DESKTOP_READY_FILE=str(work/"port.json"),
               PYTHONPATH=os.pathsep.join([str(args.source), os.environ.get("PYTHONPATH", "")]))
    config_script = r"""
$ErrorActionPreference='Stop'
. $env:TEST_WORKER
$cfg = @{access=$env:TEST_ACCESS;url=$env:TEST_URL;port=[int]$env:TEST_PORT}
$json = New-DashboardProxyConfig $cfg $env:TEST_DIR ([int]$env:TEST_BACKEND) $env:TEST_ADMIN
# Constrain direct-mode testing to loopback on the workstation.
$json.apps.http.servers.dashboard.listen = @('127.0.0.1:' + $cfg.port)
Write-AgentJson (Join-Path $env:TEST_DIR 'proxy.json') $json
"""
    for access in ("tunnel", "direct"):
        with socket.socket() as probe:
            probe.bind(("127.0.0.1", 0))
            port = probe.getsockname()[1]
        host = "dashboard.example.com" if access == "tunnel" else f"192.0.2.55:{port}"
        env["HERMES_DASHBOARD_PUBLIC_URL"] = "https://" + host
        ready = Path(env["HERMES_DESKTOP_READY_FILE"])
        ready.unlink(missing_ok=True)
        with ExitStack() as stack:
            launch = [sys.executable, "-B", "-m", "hermes_cli.main", "dashboard", "--no-open",
                      "--skip-build", "--host", "127.0.0.1", "--port", "0"]
            backend = stack.enter_context(server(launch, work, env, "native"))
            backend_port = wait_for(lambda: json.loads(ready.read_text())["port"], backend, work / "native.log")
            assert json.loads(request(backend_port, "/api/health", {})[2])["auth_required"]
            providers = json.loads(request(backend_port, "/api/auth/providers", {})[2])["providers"]
            assert any(p["name"] == "basic" and p["supports_password"] for p in providers)
            admin = "192.0.2.15" if access == "tunnel" else "127.0.0.1"
            subprocess.run(["powershell.exe", "-NoProfile", "-Command", config_script], check=True,
                           env=dict(env, TEST_WORKER=str(worker), TEST_ACCESS=access, TEST_URL=env["HERMES_DASHBOARD_PUBLIC_URL"],
                                    TEST_PORT=str(port), TEST_DIR=str(work), TEST_BACKEND=str(backend_port), TEST_ADMIN=admin))
            proxy = stack.enter_context(server([args.caddy, "run", "--config", str(work/"proxy.json")], work, env, "caddy"))
            context = ssl.create_default_context(cafile=str(work/"dashboard.crt")) if access == "direct" else None
            headers = {"Host": host, "Origin": "https://" + host}
            if access == "tunnel":
                headers.update({"CF-Connecting-IP": admin, "X-Forwarded-Proto": "https"})
            wait_for(lambda: request(port, "/login", headers, context)[0] == 200, proxy, work / "caddy.log")
            assert request(port, "/api/auth/me", headers, context)[0] == 401
            assert request(port, "/api/auth/me", dict(headers, Host="other.example.com"), context)[0] == 403
            if access == "tunnel":
                assert request(port, "/login", dict(headers, **{"CF-Connecting-IP":"192.0.2.16"}))[0] == 403
            credentials = json.dumps({"provider":"basic","username":"fixture","password":password})
            status, response_headers, _ = request(port, "/auth/password-login", dict(headers, **{"Content-Type":"application/json"}), context, credentials)
            assert status == 200, status
            cookies = "; ".join(v.split(";",1)[0] for k,v in response_headers if k.lower() == "set-cookie")
            assert cookies and request(port, "/api/auth/me", dict(headers, Cookie=cookies), context)[0] == 200
            print(access, "Hermes Dashboard authentication and host routing OK", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("source", type=Path)
    parser.add_argument("caddy", type=Path)
    with tempfile.TemporaryDirectory() as temp:
        run(parser.parse_args(), Path(temp))
