"""Optional API-key-only OpenAI-compatible endpoint for local text chat clients."""

import argparse
import http.client
import json
import os
import secrets
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import provider


def payload(incoming, model):
    rows = incoming["messages"]
    if not isinstance(rows, list) or not 1 <= len(rows) <= 128:
        raise ValueError("Invalid history")
    messages = []
    for msg in rows:
        role = msg["role"]
        text = msg["content"]
        if isinstance(text, list):
            if not all(item.get("type") == "text" and isinstance(item["text"], str) for item in text):
                raise ValueError("Only text supported")
            text = "\n".join(item["text"] for item in text)
        if role not in ("system", "developer", "user", "assistant") or not isinstance(text, str):
            raise ValueError("Only text supported")
        messages.append({"role": role, "content": text})
    if incoming.get("tools") or incoming.get("functions"):
        raise ValueError("Only text supported")
    return {"model": model, "store": False, "stream": incoming.get("stream") is True, "messages": messages}


def handler(model, local_secret):
    class Gateway(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def setup(self):
            super().setup()
            self.connection.settimeout(30)

        def allowed(self, path):
            if self.path != path:
                self.send_error(404)
                return False
            auth = self.headers.get("Authorization", "").encode()
            if not secrets.compare_digest(auth, ("Bearer " + local_secret).encode()):
                self.send_error(401)
                return False
            return True

        def begin(self, mime):
            self.send_response(200)
            self.send_header("Content-Type", mime)
            self.send_header("Cache-Control", "no-store")
            self.end_headers()

        def do_GET(self):
            if self.allowed("/v1/models"):
                self.begin("application/json")
                self.wfile.write(
                    json.dumps(
                        {
                            "object": "list",
                            "data": [{"object": "model", "id": model, "owned_by": "openai", "created": 0}],
                        }
                    ).encode()
                )

        def do_POST(self):
            if not self.allowed("/v1/chat/completions"):
                return
            try:
                n = int(self.headers.get("Content-Length", "0"))
                if not 0 < n <= 512000 or "Transfer-Encoding" in self.headers:
                    raise ValueError
                args = payload(json.loads(self.rfile.read(n)), model)
            except (ValueError, TypeError, KeyError, AttributeError, RecursionError):
                self.send_error(400, "Only text chat is supported")
                return
            started = False
            try:
                with provider.request(
                    provider.API + "/chat/completions", token=provider.api_key(), body=args
                ) as res:
                    self.begin("text/event-stream" if args["stream"] else "application/json")
                    started = True
                    while chunk := res.read1(16384):
                        self.wfile.write(chunk)
            except (provider.ProviderError, OSError, http.client.HTTPException):
                if not started:
                    self.send_error(502, "Provider unavailable")

    return Gateway


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--model", default="gpt-5-mini")
    parser.add_argument("--port", default=28444, type=int)
    args = parser.parse_args()
    os.umask(0o077)
    provider.api_key()
    target = provider.HOME / "local-app-token"
    target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    if not target.exists():
        with target.open("x") as f:
            f.write(secrets.token_urlsafe(32))
    key = target.read_text().strip()
    if not key or target.stat().st_mode & 0o077:
        raise SystemExit("Check local app-token permissions.")
    with ThreadingHTTPServer(("127.0.0.1", args.port), handler(args.model, key)) as server:
        print(f"API-key billing enabled. Local text chat at http://127.0.0.1:{args.port}/v1")
        print("Use the local-app-token file in the Mac application support directory as the client key.")
        server.serve_forever()


if __name__ == "__main__":
    try:
        main()
    except provider.ProviderError as err:
        raise SystemExit(str(err)) from None
