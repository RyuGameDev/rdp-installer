"""Exercise the pinned WebUI and cloudflared locally with synthetic data only."""
import argparse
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


def run(webui, cloudflared):
    with tempfile.TemporaryDirectory() as work:
        root = Path(work)
        home = root / "hermes"
        home.mkdir()
        agent_dir = home / "agent"
        agent_dir.mkdir()
        password = secrets.token_urlsafe(32)
        for scheme in ["http", "https"]:
            with socket.socket() as probe:
                probe.bind(("127.0.0.1", 0))
                port = probe.getsockname()[1]
            env = dict(os.environ, HERMES_HOME=str(home), HERMES_WEBUI_AGENT_DIR=str(agent_dir),
                       HERMES_WEBUI_STATE_DIR=str(home/"webui"), HERMES_WEBUI_DEFAULT_WORKSPACE=str(root/"workspace"),
                       HERMES_WEBUI_HOST="127.0.0.1", HERMES_WEBUI_PORT=str(port), HERMES_WEBUI_PASSWORD=password)
            if scheme == "https":
                assert len(tls(root,"127.0.0.1")) == 64
                env.update(HERMES_WEBUI_TLS_CERT=str(root/"dashboard.crt"), HERMES_WEBUI_TLS_KEY=str(root/"dashboard.key"))
            def request(path, method="GET", body=None, headers=None):
                conn = (http.client.HTTPSConnection("127.0.0.1",port,timeout=4,context=ssl.create_default_context(cafile=str(root/"dashboard.crt")))
                        if scheme == "https" else http.client.HTTPConnection("127.0.0.1",port,timeout=4))
                try:
                    conn.request(method,path,body,headers or {})
                    resp=conn.getresponse()
                    return resp.status, resp.getheader("Set-Cookie"), resp.read()
                finally:
                    conn.close()
            with (root/"webui.log").open("w",encoding="utf-8") as log:
                proc=subprocess.Popen([sys.executable,str(webui/"server.py")],cwd=webui,env=env,stdout=log,stderr=log)
                try:
                    for _ in range(100):
                        if proc.poll() is not None:
                            raise RuntimeError("WebUI exited before startup: "+(root/"webui.log").read_text(errors="replace")[-600:])
                        try:
                            if request("/health")[0]==200: break
                        except OSError: pass
                        time.sleep(.2)
                    else: raise RuntimeError("WebUI did not become healthy")
                    assert request("/api/sessions")[0] == 401
                    status,cookie,_=request("/api/auth/login","POST",json.dumps({"password":password}),
                                          {"Content-Type":"application/json","Origin":f"{scheme}://127.0.0.1:{port}"})
                    assert status == 200 and cookie, status
                    assert request("/api/sessions",headers={"Cookie":cookie.split(";")[0]})[0] == 200
                    print(scheme, "health, login and authenticated sessions OK")
                finally:
                    proc.terminate()
                    proc.wait(10)
        config = root/"cloudflared.yml"
        config.write_text(json.dumps({"tunnel":"d5219318-5661-4136-8d82-973ab8fc1571","credentials-file":str(root/"dummy.json"),
            "ingress":[{"hostname":"chat.example.com","service":"http://127.0.0.1:8787"},{"service":"http_status:404"}]}),encoding="utf-8")
        subprocess.run([str(cloudflared),"tunnel","--config",str(config),"ingress","validate"],check=True)


if __name__ == "__main__":
    parser=argparse.ArgumentParser()
    parser.add_argument("webui",type=Path)
    parser.add_argument("cloudflared",type=Path)
    args=parser.parse_args()
    run(args.webui,args.cloudflared)
