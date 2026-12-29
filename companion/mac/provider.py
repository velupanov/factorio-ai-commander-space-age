"""Mac-only credentials and inference for the personal Factorio agent."""

import base64
import hashlib
import http.client
import json
import os
import secrets
import socket
import tempfile
import threading
import time
import uuid
import webbrowser
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlencode, urlsplit

from conversation import messages

HOME = Path.home() / "Library/Application Support/Factorio Commander"
AUTH = "https://auth.openai.com"
API = "https://api.openai.com/v1"
GRANT = "chatgpt.tokens.use.direct"
DYNAMIC = "dynamic_agent_client"
TOKEN = AUTH + "/api/accounts/oauth/token"
DISCOVERY = AUTH + "/.well-known/openid-configuration"
LIMIT = 16_000_000
ASTRA = "gpt-6.3-astra"


class ContextExceeded(Exception):
    pass


class ProviderError(Exception):
    """Messages are local diagnostics only. Never include requests, tokens or response bodies."""


class SummaryRejected(ProviderError):
    """The selected model explicitly rejected the optional summary parameter."""


class TierRejected(ProviderError):
    """Explicit parameter rejection before generation began."""


def save(path, data):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as f:
        json.dump(data, f)
    os.replace(f.name, path)


def load(path):
    if not path.exists():
        return {}
    if path.stat().st_mode & 0o077:
        raise ProviderError("Check private file permissions.")
    return json.loads(path.read_text())


class InferenceControl:
    """Only the current generation's socket may be interrupted. Auth is separate."""

    def __init__(self):
        self.lock = threading.Lock()
        self.sock: socket.socket | None = None
        self.cancelled = False

    def attach(self, sock):
        with self.lock:
            if self.cancelled:
                raise ProviderError("Generation superseded.")
            self.sock = sock

    def detach(self):
        with self.lock:
            self.sock = None

    def cancel(self):
        with self.lock:
            self.cancelled = True
            if self.sock is not None:
                try:
                    self.sock.shutdown(socket.SHUT_RDWR)
                except OSError:
                    pass


@contextmanager
def request(url, token=None, body=None, form=False, control=None):
    address = urlsplit(url)
    if address.scheme != "https" or address.netloc not in ("auth.openai.com", "api.openai.com"):
        raise ProviderError("Unexpected provider endpoint.")
    conn = http.client.HTTPSConnection(address.netloc, timeout=300)
    try:
        # Construct a new request. No forwarded HTTP headers, cookies, client identifiers or redirects.
        headers = {}
        if token:
            headers["Authorization"] = "Bearer " + token
        if body is not None:
            headers["Content-Type"] = "application/x-www-form-urlencoded" if form else "application/json"
            body = (
                urlencode(body)
                if form
                else json.dumps(body, allow_nan=False, ensure_ascii=False, separators=(",", ":"))
            ).encode()
        if control is not None:
            conn.connect()
            control.attach(conn.sock)
        conn.request("POST" if body is not None else "GET", address.path, body, headers)
        res = conn.getresponse()
        if res.status != 200:
            if res.status in (400, 413, 422):
                raw = res.read(65536)
                if b"context_length_exceeded" in raw:
                    raise ContextExceeded
                if res.status in (400, 422):
                    try:
                        error = json.loads(raw)["error"]
                    except (ValueError, TypeError, KeyError):
                        error = None
                    if isinstance(error, dict) and error.get("param") in (
                        "reasoning.summary",
                        "reasoning_summary",
                    ):
                        raise SummaryRejected("Summaries unsupported.")
                    if isinstance(error, dict) and error.get("param") == "service_tier":
                        raise TierRejected("Requested service tier unavailable.")
            raise ProviderError(f"Provider returned HTTP {res.status}.")
        yield res
    finally:
        if control is not None:
            control.detach()
        conn.close()


def fetch(url, **kwargs):
    with request(url, **kwargs) as res:
        return json.loads(res.read(LIMIT))


def identity(id_token, client, nonce):
    import jwt

    config = fetch(DISCOVERY)
    if config["issuer"] != AUTH:
        raise ProviderError("Unexpected issuer.")
    kid = jwt.get_unverified_header(id_token)["kid"]
    keys = fetch(config["jwks_uri"])["keys"]
    key = next(k for k in keys if k["kid"] == kid and k["kty"] == "RSA")
    claims = jwt.decode(
        id_token,
        jwt.PyJWK.from_dict(key).key,
        algorithms=["RS256"],
        issuer=AUTH,
        audience=client,
        options={"require": ["sub", "exp", "nonce"]},
    )
    if claims["nonce"] != nonce or claims.get("azp", client) != client:
        raise ProviderError("Invalid identity response.")
    return claims["sub"]


def exchange(client, values):
    return fetch(TOKEN, form=True, body={**values, "client_id": client, "resource": API})


def store_tokens(path, account, tokens):
    scope = tokens.get("scope", account.get("scope", ""))
    if GRANT not in scope.split():
        raise ProviderError("This agent does not have ChatGPT plan permission.")
    refresh = tokens.get("refresh_token") or account.get("refresh_token")
    if not refresh or not tokens.get("access_token"):
        raise ProviderError("Incomplete token response.")
    data = {
        **account,
        "scope": scope,
        "refresh_token": refresh,
        "access_token": tokens["access_token"],
        "expires": time.time() + int(tokens["expires_in"]),
    }
    save(path, data)
    return data


def complete(path, saved, params, nonce, redirect, verifier):
    if "error" in params or not params.get("code"):
        raise ProviderError("Authorization cancelled or denied.")
    client = params.get("client_id", saved.get("client"))
    if not client or client == DYNAMIC or client != saved.get("client", client):
        raise ProviderError("Missing or unexpected agent registration.")
    tokens = exchange(
        client,
        {
            "grant_type": "authorization_code",
            "code": params["code"],
            "code_verifier": verifier,
            "redirect_uri": redirect,
        },
    )
    sub = identity(tokens["id_token"], client, nonce)
    if sub != saved.get("sub", sub):
        raise ProviderError("Account mismatch. Use your original registration.")
    store_tokens(path, {"client": client, "sub": sub}, tokens)


def login(home=HOME):
    path = home / "account.json"
    saved = load(path)
    host_path = home / "host.json"
    host = load(host_path)
    if not host:
        host = {"id": uuid.uuid4().urn}
        save(host_path, host)
    state, nonce, verifier = (secrets.token_urlsafe(48) for _ in range(3))
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).decode().rstrip("=")
    reply = {}

    class Callback(BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass

        def do_GET(self):
            uri = urlsplit(self.path)
            fields = parse_qs(uri.query)
            if (
                uri.path != "/auth/callback"
                or fields.get("state") != [state]
                or any(len(v) != 1 for v in fields.values())
            ):
                self.send_error(400)
                return
            reply.update({k: v[0] for k, v in fields.items()})
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Referrer-Policy", "no-referrer")
            self.end_headers()
            self.wfile.write(b"Return to Factorio Commander on your Mac to check sign-in.")

    with HTTPServer(("127.0.0.1", 0), Callback) as listener:
        listener.timeout = 1
        redirect = f"http://127.0.0.1:{listener.server_port}/auth/callback"
        query = {
            "client_id": saved.get("client", DYNAMIC),
            "response_type": "code",
            "ext_agent_host_id": host["id"],
            "scope": "openid profile email offline_access resource.invoke " + GRANT,
            "resource": API,
            "state": state,
            "nonce": nonce,
            "redirect_uri": redirect,
            "code_challenge": challenge,
            "code_challenge_method": "S256",
        }
        if "client" not in saved:
            query["agent_name_hint"] = "Factorio Commander Companion"
        print("Continue with ChatGPT in your browser. Review the agent and plan permissions.")
        if not webbrowser.open(AUTH + "/api/accounts/authorize?" + urlencode(query)):
            raise ProviderError("Unable to open the browser.")
        end = time.monotonic() + 300
        while not reply and time.monotonic() < end:
            listener.handle_request()
    complete(path, saved, reply, nonce, redirect, verifier)
    print("ChatGPT plan connected.")


def logout(home=HOME):
    path = home / "account.json"
    data = load(path)
    refresh = data.get("refresh_token")
    if not refresh:
        return
    for wait in (0, 1, 3):
        time.sleep(wait)
        try:
            url = fetch(DISCOVERY)["revocation_endpoint"]
            with request(
                url,
                form=True,
                body={"token": refresh, "token_type_hint": "refresh_token", "client_id": data["client"]},
            ):
                break
        except (OSError, ProviderError, http.client.HTTPException):
            continue
    else:
        print("Remote revocation unconfirmed. Disconnect the agent in ChatGPT Settings.")
    save(path, {k: data[k] for k in ("client", "sub")})
    print("Local session cleared.")


def plan_token(home=HOME):
    path = home / "account.json"
    account = load(path)
    if not account.get("refresh_token") or GRANT not in account.get("scope", "").split():
        raise ProviderError("Run login on the Mac first.")
    if time.time() + 120 >= account["expires"]:
        tokens = exchange(
            account["client"], {"grant_type": "refresh_token", "refresh_token": account["refresh_token"]}
        )
        account = store_tokens(path, account, tokens)
    return account["access_token"]


def api_key():
    key = os.environ.get("OPENAI_API_KEY")
    path = Path(__file__).resolve().parents[2] / ".env.local"
    if not key and path.is_file():
        for line in path.read_text().splitlines():
            if line.startswith("OPENAI_API_KEY="):
                key = line.split("=", 1)[1].strip().strip("'\"")
    if not key:
        raise ProviderError("API mode requires an OpenAI API key on the Mac.")
    return key


def actual_tier(response):
    value = response.get("service_tier")
    if value in ("priority", "fast"):
        return "fast"
    if value in ("default", "standard", "normal"):
        return "normal"
    return None


SUMMARY_CHARS = 600


def streamed(res, progress=None, summaries=False):
    # Only public summary_text fields, never reasoning_text, encrypted
    # content, output_text, arbitrary event data or the compaction memo.
    parts: dict[tuple[int, int], str] = {}
    shown = ""
    stamp = 0.0

    def summary(event, kind):
        nonlocal stamp, shown

        def put(index, value, append=False):
            if isinstance(value, str) and (index in parts or len(parts) < 24):
                prefix = parts.get(index, "") if append else ""
                parts[index] = (prefix + value[:SUMMARY_CHARS])[:SUMMARY_CHARS]

        def item_summary(index, item):
            if isinstance(item, dict) and item.get("type") == "reasoning":
                for i, part in enumerate(item.get("summary") or []):
                    if isinstance(part, dict) and part.get("type") == "summary_text":
                        put((index, i), part.get("text"))

        key = (event.get("output_index", 0), event.get("summary_index", 0))
        if kind == "response.reasoning_summary_text.delta":
            put(key, event.get("delta"), True)
        elif kind == "response.reasoning_summary_text.done":
            put(key, event.get("text"))
        elif kind == "response.reasoning_summary_part.done":
            part = event.get("part") or {}
            if part.get("type") == "summary_text":
                put(key, part.get("text"))
        elif kind == "response.output_item.done":
            item_summary(key[0], event.get("item"))
        elif kind == "response.completed":
            for i, item in enumerate((event.get("response") or {}).get("output") or []):
                item_summary(i, item)
        else:
            return
        now = time.monotonic()
        if kind.endswith(".delta") and now - stamp < 0.35:
            return
        visible = " ".join(parts[k] for k in sorted(parts))[:SUMMARY_CHARS].strip()
        if visible and shown != visible:
            progress("summary", visible)
            stamp, shown = now, visible

    text: list[str] = []
    size = 0
    while line := res.readline(LIMIT):
        size += len(line)
        if size > 256_000_000:
            break
        if not line.startswith(b"data:"):
            continue
        data = line[5:].strip()
        if data == b"[DONE]":
            break
        event = json.loads(data)
        kind = event["type"]
        if progress:
            if summaries:
                summary(event, kind)
            if kind.startswith(("response.reasoning.", "response.reasoning_")) or (
                kind == "response.output_item.added" and event.get("item", {}).get("type") == "reasoning"
            ):
                progress("reasoning")
            elif kind in ("response.created", "response.in_progress"):
                progress("processing")
            elif kind == "response.output_text.delta" and not text:
                progress("writing")
            elif kind == "response.completed":
                progress("received", actual_tier(event.get("response") or {}))
        if event["type"] == "response.output_text.delta":
            text.append(event["delta"])
        if event["type"] == "response.completed" and text:
            return "".join(text)
        if event["type"] in ("response.incomplete", "response.failed", "error"):
            if b"context_length_exceeded" in data:
                raise ContextExceeded
            break
    raise ProviderError("Incomplete ChatGPT response.")


class Model:
    def __init__(self, backend, name=None):
        self.backend = backend
        self.name = name or ASTRA
        self.allow_summary = backend == "plan"
        self.fast_supported = backend == "api"
        self.effort = "high" if self.name == ASTRA else None
        self.window = 922000 if self.name == ASTRA else 128000
        if backend == "plan":
            models = fetch(API + "/models", token=plan_token())["models"]
            info = next((m for m in models if m.get("visibility") == "list" and m["slug"] == self.name), None)
            if not info:
                raise ProviderError("Selected model unavailable on this account.")
            self.fast_supported = any(
                v.get("id") in ("priority", "fast")
                for v in info.get("service_tiers") or []
                if isinstance(v, dict)
            ) or "fast" in (info.get("additional_speed_tiers") or [])
            self.default_window = info.get("context_window") or self.window
            self.window = info.get("max_context_window") or self.default_window
            levels = {x["effort"] for x in info.get("supported_reasoning_levels", [])}
            if self.name == ASTRA and "adaptive" in levels:
                self.effort = "adaptive"
            if self.effort and levels and self.effort not in levels:
                raise ProviderError("Requested reasoning level unavailable.")
        elif backend == "api":
            api_key()
        else:
            raise ProviderError("Invalid backend.")
        print(
            f"Using {backend} model {self.name}, reasoning {self.effort or 'default'}, window {self.window}."
        )

    def __call__(self, instructions, context, *, fast=False, progress=None, control=None):
        # Speed is independent of model, reasoning effort and context size.
        turns = messages(context)
        tier = {"service_tier": "priority"} if fast and self.fast_supported else {}
        try:
            return self._generate(instructions, turns, tier, progress, control)
        except TierRejected:
            if not tier:
                raise
            if progress:
                progress("request", "normal")
            return self._generate(instructions, turns, {}, progress, control)

    def _generate(self, instructions, turns, tier, progress, control):
        options = {"control": control} if control is not None else {}
        if self.backend == "plan":
            body = {
                "model": self.name,
                "store": False,
                "stream": True,
                "instructions": instructions,
                "input": turns,
                **tier,
            }
            summaries = self.allow_summary and getattr(progress, "summaries", False) is True
            if self.effort or summaries:
                body["reasoning"] = {
                    **({"effort": self.effort} if self.effort else {}),
                    **({"summary": "auto"} if summaries else {}),
                }
            try:
                with request(API + "/responses", token=plan_token(), body=body, **options) as res:
                    return json.loads(streamed(res, progress, summaries))
            except SummaryRejected:
                if not summaries:
                    raise
                self.allow_summary = False
                return self._generate(instructions, turns, tier, progress, control)
        payload = {
            "model": self.name,
            "store": False,
            "messages": [{"role": "developer", "content": instructions}, *turns],
            "response_format": {"type": "json_object"},
            **tier,
        }
        if self.effort:
            payload["reasoning_effort"] = self.effort
        result = fetch(API + "/chat/completions", token=api_key(), body=payload, **options)
        if progress:
            progress("received", actual_tier(result))
        return json.loads(result["choices"][0]["message"]["content"])
