"""Private single-player gateway. There is deliberately no general inference endpoint."""

import argparse
import fcntl
import http.client
import json
import os
import queue
import re
import socket
import subprocess
import sys
import threading
import time

import field_tools
from agent import ROOT, Agent
from conversation import TooLong
from pairing import PRIVATE, check_address, generate, package, tls_context
from provider import (
    HOME,
    ContextExceeded,
    InferenceControl,
    Model,
    ProviderError,
    load,
    login,
    logout,
)

MAX_REPLY = 68_000_000


class Unavailable(Exception):
    pass


class Tunnel:
    def __init__(self, stream):
        self.stream = stream
        self.session = None
        self.scope: dict[str, int] = {}

    def call(self, cmd, args):
        req = json.dumps(
            {"cmd": cmd, "args": args, "session": self.session, **self.scope},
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
                        "turn_id": args.get("turn_id"),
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
        if self.scope and isinstance(data, dict):
            if data.get("interrupted"):
                raise CancelledTurn
            if data.get("steered"):
                raise Steered(data)
        return data


def chat(text):
    # Prevent rich-text links and never split a UTF-8 character.
    return text.replace("[", "(").replace("]", ")")


class CancelledTurn(Exception):
    pass


class Steered(Exception):
    def __init__(self, data):
        self.data = data


TOOL_CHARS = 120
TOOL_ROWS = 6


def excerpt(data):
    # Only tool arguments and projected results. Do not copy model context,
    # transport envelopes or arbitrary large layouts to the game.
    hidden = {
        "token",
        "secret",
        "password",
        "api_key",
        "authorization",
        "session",
        "history",
        "summary",
        "metadata",
        "reasoning",
        "encrypted_content",
        "cookie",
        "instructions",
        "dialog",
        "prompt",
        "player",
        "question",
        "steering",
    }

    def small(v, depth):
        if depth > 7:
            return "…"
        if isinstance(v, dict):
            return {
                k: ("[redacted]" if k.lower() in hidden else small(value, depth + 1))
                for i, (k, value) in enumerate(v.items())
                if i < 32
            }
        if isinstance(v, list):
            return [small(value, depth + 1) for value in v[:24]]
        if isinstance(v, str):
            return v[: TOOL_CHARS + 1]
        return v

    raw = json.dumps(small(data, 0), ensure_ascii=False, separators=(",", ":"))
    return chat(raw if len(raw) <= TOOL_CHARS else raw[: TOOL_CHARS - 1] + "…")


class ModelProgress:
    def __init__(self, callback, summaries):
        self.callback = callback
        self.summaries = summaries

    def __call__(self, phase, value=None):
        self.callback(phase, value)


class TurnProgress:
    """One response, including any tool calls and context compaction."""

    def __init__(self, tunnel, event, model):
        self.tunnel = tunnel
        self.turn = event["turn_id"]
        self.model = model
        self.window = getattr(model, "window", 128000)
        self.default_window = getattr(model, "default_window", self.window)
        self.fast = event.get("tier") == "fast"
        self.tier = "local"
        self.step = 0
        self.previous = None
        self.watch = type(event.get("revision")) is int
        self.details = event.get("activity_details") is True
        self.summary = ""
        self.tools: list[dict] = []
        self.dirty = False

    def tool_status(self, name, args, result=None):
        if not self.details or not re.fullmatch(r"[a-z][a-z0-9_]{0,62}", name):
            return
        if result is None:
            self.tools = self.tools[-(TOOL_ROWS - 1) :] + [{"name": name, "input": excerpt(args)}]
        elif self.tools and self.tools[-1]["name"] == name:
            self.tools[-1] = {**self.tools[-1], "output": excerpt(result)}
        self.dirty = True
        self.phase("order" if name.startswith("propose_") or name == "revise_task" else "inspect")

    def phase(self, stage, tier=None, *, heartbeat=False):
        if tier:
            self.tier = tier
        state = (stage, self.tier, self.step)
        if state == self.previous and not heartbeat and not self.dirty:
            return
        self.previous = state
        status = {"turn_id": self.turn, "phase": stage, "tier": self.tier, "step": self.step}
        if self.details and self.dirty:
            status.update(summary=self.summary, tools=list(self.tools))
            self.dirty = False
        ack = self.tunnel.call("answer_status", status)
        if not ack.get("active"):
            raise CancelledTurn

    def __call__(self, prompt, data):
        compact = "summary_tokens" in data
        if not compact:
            self.step += 1
            if self.summary:
                self.summary = ""
                self.dirty = True
        self.tier = "normal"
        if self.fast and self.model.fast_supported:
            self.tier = "requested"
        self.phase("compact" if compact else "request")

        def update(phase, tier=None):
            if phase == "summary":
                if self.details and not compact and isinstance(tier, str):
                    self.summary = chat(" ".join(tier.split())[:600])
                    self.dirty = True
                    self.phase("reasoning")
                return
            self.phase("compact" if compact else phase, tier)

        if not self.watch:
            return self.model(
                prompt, data, fast=self.fast, progress=ModelProgress(update, self.details and not compact)
            )
        # One thread owns all game I/O. Only inference runs concurrently.
        # Wake up even if the provider sends no tokens during reasoning.
        control = InferenceControl()
        changes: queue.SimpleQueue = queue.SimpleQueue()

        def generate():
            last = None

            def emit(phase, tier=None):
                nonlocal last
                if last != (phase, tier):
                    changes.put(("phase", (phase, tier)))
                    last = (phase, tier)

            try:
                result = self.model(
                    prompt,
                    data,
                    fast=self.fast,
                    progress=ModelProgress(emit, self.details and not compact),
                    control=control,
                )
                changes.put(("result", result))
            except Exception as err:  # noqa: BLE001 - re-raise on the game I/O thread
                changes.put(("error", err))

        worker = threading.Thread(target=generate, daemon=True, name="Commander inference")
        worker.start()
        try:
            while True:
                try:
                    kind, value = changes.get(timeout=0.4)
                except queue.Empty:
                    assert self.previous is not None
                    self.phase(self.previous[0], heartbeat=True)
                    continue
                if kind == "phase":
                    update(*value)
                elif kind == "error":
                    raise value
                else:
                    return value
        finally:
            control.cancel()
            worker.join(timeout=0.15)

    def game(self, name, args):
        stage = "inspect"
        if name in ("history", "compact"):
            stage = "context"
        elif name in ("propose", "propose_tasks", "revise_task"):
            stage = "order"
        elif name in ("blueprint_preview", "circuit_preview", "robot_preview") or name.startswith("preview_"):
            stage = "design"
        elif name in (
            "route_status",
            "route_via",
            "world",
            "map_chunks",
            "map_search",
            "map_area",
            "map_pin",
            "map_pins",
        ):
            stage = "map"
        elif name in ("factory_lookup", "factory_floor"):
            stage = "supplies"
        elif name in ("turret_scan", "circuit_scan"):
            stage = "inspect"
        self.phase(stage)
        if name == "map_pin":
            args = {**args, "turn_id": self.turn}
        return self.tunnel.call(name, args)


def choose_detour(tunnel, model, event):
    """One bounded choice among open paths. No chat, work orders or map labels."""
    data = field_tools.route(event["route"])
    options = data.get("options", [])
    if not data["walking"] or not options:
        return
    default = options[0]["choice"]
    selected = default
    if model is not None and len(options) > 1:
        control = InferenceControl()
        result: queue.Queue = queue.Queue(maxsize=1)

        def choose():
            try:
                reply = model(
                    "Choose a short walk around an obstruction toward goal_x,goal_y. "
                    "Options are reachable exits with length in half-tile steps. "
                    'Return only {"choice": <integer from options>}.',
                    {k: v for k, v in data.items() if k != "id"},
                    control=control,
                )
                result.put(reply.get("choice"))
            except (
                ProviderError,
                ContextExceeded,
                http.client.HTTPException,
                OSError,
                subprocess.SubprocessError,
                ValueError,
                TypeError,
                KeyError,
                AttributeError,
                IndexError,
            ):
                # Model availability must never interrupt an existing walk.
                result.put(default)

        threading.Thread(target=choose, daemon=True, name="Commander detour").start()
        try:
            choice = result.get(timeout=6)
            if type(choice) is int and any(choice == row["choice"] for row in options):
                selected = choice
        except queue.Empty:
            pass
        finally:
            control.cancel()
    tunnel.call("route_choice", {"id": data["id"], "choice": selected})


def handle_turn(tunnel, agent, event, context):
    if event.get("alert") == "detour" and isinstance(event.get("route"), dict):
        choose_detour(tunnel, agent.model, event)
        return
    turn = event.get("turn_id")
    model = agent.model
    progress = (
        TurnProgress(tunnel, {**event, "activity_details": context.get("activity_details")}, model)
        if type(turn) is int and event.get("question")
        else None
    )
    while True:
        record = True
        if progress and progress.watch:
            tunnel.scope = {"turn_id": turn, "revision": event["revision"]}
        try:
            try:
                game = tunnel.call
                if progress:
                    progress.phase("steering" if event.get("steering") else "context")
                    if model:
                        agent.model = progress
                    game = progress.game
                reply = agent.turn(event, context, game)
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
                record = False
                print("Request failed", type(err).__name__, flush=True)
                reply = "Could not complete the request. Check the Mac connection, model sign-in and arguments. Try /fai-ask help."
            if reply:
                if not context.get("long_chat") and len(reply.encode()) > 2000:
                    reply = "Update your Windows mod and relay to 0.5.0 for long answers."
                args = {"message": chat(reply), "record": record}
                if type(turn) is int:
                    args["turn_id"] = turn
                tunnel.call("reply", args)
            return
        except Steered as change:
            # The save owns the ordered updates. Never replay a rejected tool
            # or discard successful tool results when replacing a generation.
            data = change.data
            if not progress or not progress.watch or data["revision"] <= event["revision"]:
                raise Unavailable
            event.update(
                revision=data["revision"],
                steering=data["steering"],
                dialog=data["dialog"],
                submitted=data["submitted"],
            )
            if "goal" in data:
                context["goal"] = data["goal"]
            progress.previous = None
            progress.tools = []
            progress.summary = ""
            progress.dirty = progress.details
        except CancelledTurn:
            return
        finally:
            agent.model = model
            tunnel.scope = {}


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
                if automatic and agent.model is None and load(HOME / "account.json").get("refresh_token"):
                    try:
                        agent.model = Model("plan")
                    except ProviderError:
                        print("Model unavailable. Continuing in local mode.", flush=True)
                handle_turn(tunnel, agent, poll["event"], poll.get("context", {}))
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
