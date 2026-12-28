"""Private single-player gateway. There is deliberately no general inference endpoint."""

import argparse
import fcntl
import http.client
import json
import os
import re
import socket
import subprocess
import sys
import time

from agent import ROOT, Agent
from conversation import TooLong
from pairing import PRIVATE, check_address, generate, package, tls_context
from provider import HOME, ContextExceeded, Model, ProviderError, load, login, logout

MAX_REPLY = 68_000_000


class Unavailable(Exception):
    pass


class Tunnel:
    def __init__(self, stream):
        self.stream = stream
        self.session = None

    def call(self, cmd, args):
        req = json.dumps(
            {"cmd": cmd, "args": args, "session": self.session},
            separators=(",", ":"),
            allow_nan=False,
            ensure_ascii=False,
        ).encode()
        if len(req) > 48000 and cmd in ("blueprint_preview", "propose"):
            # Reassemble one typed layout locally. Fragments cannot start a job.
            if cmd == "propose" and args.get("action") not in (
                "blueprint",
                "solar",
                "steam",
                "iron-plate",
                "copper-plate",
                "circuit",
            ):
                raise ValueError("Request too large")
            data = json.dumps(args, ensure_ascii=False, separators=(",", ":"), allow_nan=False)
            if len(data.encode()) > 10_000_000:
                raise ValueError("Layout too large")
            for index, start in enumerate(range(0, len(data), 7800), 1):
                result = self.call(
                    "layout_part",
                    {
                        "kind": cmd,
                        "index": index,
                        "final": start + 7800 >= len(data),
                        "message": data[start : start + 7800],
                    },
                )
            return result
        if len(req) > 48000 and cmd in ("reply", "compact"):
            key = "message" if cmd == "reply" else "summary"
            data = args[key]
            if len(data.encode()) > 10_000_000:
                raise ValueError("Text too large")
            # At most six JSON bytes per Unicode character, including control escapes.
            for index, start in enumerate(range(0, len(data), 7800), 1):
                result = self.call(
                    "text_part",
                    {
                        "kind": cmd,
                        "index": index,
                        "final": start + 7800 >= len(data),
                        "message": data[start : start + 7800],
                        "through": args.get("through"),
                    },
                )
            return result
        if len(req) > 48000:
            raise ValueError("Request too large")
        self.stream.write(req + b"\n")
        self.stream.flush()
        line = self.stream.readline(MAX_REPLY)
        if not line.endswith(b"\n"):
            raise ConnectionError
        response = json.loads(line)
        if not response.get("ok"):
            if response.get("unavailable"):
                raise Unavailable
            raise ValueError("Game rejected the request")
        data = response["data"]
        if isinstance(data, dict) and data.get("relink"):
            self.session = None
            raise Unavailable
        return data


def chat(text):
    # Prevent rich-text links and never split a UTF-8 character.
    return text.replace("[", "(").replace("]", ")")


def run_client(tunnel, model, proactive, automatic=False, stop=None):
    agent = Agent(model, proactive)
    while stop is None or not stop.exists():
        try:
            poll = tunnel.call("poll", {})
            session = poll["session"]
            if not isinstance(session, str) or not re.fullmatch("[a-f0-9]{32}", session):
                raise ConnectionError
            if tunnel.session != session:
                agent = Agent(model, proactive)
                tunnel.session = session
                print("Single-player game linked.", flush=True)
            if poll.get("event"):
                record = True
                try:
                    if automatic and agent.model is None and load(HOME / "account.json").get("refresh_token"):
                        agent.model = Model("plan")
                    reply = agent.turn(poll["event"], poll.get("context", {}), tunnel.call)
                except Unavailable:
                    raise
                except TooLong as err:
                    record = False
                    reply = str(err)
                except ContextExceeded:
                    record = False
                    reply = "The model rejected this context size. Please split this message."
                except (
                    ProviderError,
                    http.client.HTTPException,
                    OSError,
                    subprocess.SubprocessError,
                    ValueError,
                    TypeError,
                    KeyError,
                    AttributeError,
                    IndexError,
                ) as err:
                    print("Request failed", type(err).__name__, flush=True)
                    reply = "Could not complete the request. Check the Mac connection, model sign-in and arguments. Try /fai-ask help."
                if reply:
                    if not poll.get("context", {}).get("long_chat") and len(reply.encode()) > 2000:
                        reply = "Update your Windows mod and relay to 0.5.0 for long answers."
                    tunnel.call("reply", {"message": chat(reply), "record": record})
            time.sleep(0.75)
        except Unavailable:
            time.sleep(1)


def serve(directory, backend, name, proactive):
    host, port = (directory / "pair/mac.txt").read_text().strip().split(":")
    host = check_address(host)
    ctx = tls_context(directory)
    automatic = backend == "auto"
    if automatic:
        backend = "plan" if load(HOME / "account.json").get("refresh_token") else "local"
    model = None if backend == "local" else Model(backend, name)
    with socket.create_server((host, int(port)), backlog=2) as server:
        print(
            f"Commander listening on the paired address, port {port}, mode {backend}. Ctrl+C stops it.",
            flush=True,
        )
        server.settimeout(1)
        stop = directory / "stop"
        while not stop.exists():
            try:
                raw, _ = server.accept()
            except TimeoutError:
                continue
            with raw:
                try:
                    raw.settimeout(6)
                    with ctx.wrap_socket(raw, server_side=True) as tls:
                        tls.settimeout(150)
                        with tls.makefile("rwb") as stream:
                            print("Authenticated Windows relay.", flush=True)
                            run_client(Tunnel(stream), model, proactive, automatic, stop)
                except (OSError, ValueError, TypeError, KeyError, AttributeError):
                    print("Connection ended.", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="action", required=True)
    pair = sub.add_parser("pair", help="Create one private Windows package")
    pair.add_argument("--bind", default="127.0.0.1")
    pair.add_argument("--port", default=28443, type=int)
    sub.add_parser("package", help="Refresh Windows archive with the existing pairing")
    sub.add_parser("login", help="Continue with ChatGPT")
    sub.add_parser("logout")
    sub.add_parser("stop", help="Stop the paired gateway after its current request")
    start = sub.add_parser("serve")
    start.add_argument("--backend", choices=["auto", "plan", "api", "local"], default="auto")
    start.add_argument("--model")
    start.add_argument(
        "--proactive",
        action="store_true",
        help="Allow automatic model calls on local alerts, including plan usage or API charges",
    )
    options = parser.parse_args()
    os.umask(0o077)
    if options.action == "pair":
        if not 1024 <= options.port <= 65535:
            parser.error("Choose a port from 1024 to 65535.")
        generate(PRIVATE, options.bind, options.port)
        package()
    elif options.action == "package":
        package()
    elif options.action == "login":
        login()
    elif options.action in ("stop", "logout"):
        if PRIVATE.is_dir():
            (PRIVATE / "stop").touch()
        if options.action == "logout":
            logout()
        else:
            print("Stopping Commander after the current request.")
    elif options.action == "serve":
        if not (ROOT / "rust/target/debug/fai-mcp").is_file():
            raise SystemExit("Build fai-mcp first.")
        with (PRIVATE / "serve.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            (PRIVATE / "stop").unlink(missing_ok=True)
            serve(PRIVATE, options.backend, options.model, options.proactive)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        pass
    except ProviderError as err:
        sys.exit(str(err))
    except FileExistsError:
        sys.exit("Pairing already exists. Use package to refresh it.")
    except BlockingIOError:
        sys.exit("Commander is already running.")
    except Exception as err:  # noqa: BLE001 - conceal provider and login diagnostics
        # Never print a callback, token, request, provider response or network address.
        sys.exit(f"Commander failed ({type(err).__name__}). Check setup and pairing.")
