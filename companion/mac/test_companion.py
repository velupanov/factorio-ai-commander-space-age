"""Local-only regression and transport tests. No real credentials or paid requests."""

import io
import json
import socket
import ssl
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import agent
import commander
import compat
import pairing
import provider

CTX = {"surface": "nauvis", "x": 11, "y": 12, "unlocked": dict.fromkeys(agent.UNLOCKS, True)}
BUDGET = {"generators": {"steam-engine": {"w": 3600000, "n": 4}}, "boilers": 1, "use_w": 2200000}


class PrivacyTests(unittest.TestCase):
    def test_api_proxy_drops_client_metadata(self):
        raw = {
            "model": "private-client",
            "metadata": {"IP": "leak"},
            "user": "secret",
            "stream": True,
            "messages": [
                {
                    "role": "user",
                    "name": "leak",
                    "content": [{"type": "text", "text": "Hello", "version": "leak"}],
                }
            ],
        }
        self.assertEqual(
            compat.payload(raw, "fixed"),
            {
                "stream": True,
                "model": "fixed",
                "store": False,
                "messages": [{"role": "user", "content": "Hello"}],
            },
        )
        with self.assertRaises(ValueError):
            compat.payload(
                {
                    "messages": [
                        {"role": "user", "content": [{"type": "image_url", "url": "https://example.org"}]}
                    ]
                },
                "fixed",
            )

    def test_project_only_game_data(self):
        requests = []

        def game(name, args):
            self.assertEqual((name, args), ("power", {}))
            return {
                "budget": {**BUDGET, "client": "client-secret"},
                "sample": {"networks": [{"low": 8, "version": "client-secret"}], "headers": "client-secret"},
            }

        def model(prompt, context):
            requests.append(json.dumps([prompt, context]))
            if len(requests) == 1:
                return {"tool": "power", "args": {}}
            self.assertEqual(context["results"][0]["result"]["headroom_kw"], -400)
            return {"answer": "Add 730 kW including reserve."}

        result = agent.Agent(model).turn(
            {"question": "Optimize my power", "player": "Alice", "ip": "client-secret"},
            {**CTX, "mods": "client-secret", "version": "client-secret"},
            game,
        )
        self.assertIn("730", result)
        self.assertIn("Alice", requests[0])
        self.assertNotIn("client-secret", str(requests))

    def test_no_arbitrary_actions(self):
        seen = []

        def model(prompt, context):
            if context["results"]:
                return {"answer": "blocked"}
            return {"tool": "build", "args": {"mode": "instant"}}

        self.assertEqual(
            agent.Agent(model).turn({"question": "Build now"}, CTX, lambda *a: seen.append(a)), "blocked"
        )
        self.assertFalse(seen)

    def test_no_proactive_mutation_and_no_default_model_spend(self):
        calls = []

        def model(prompt, context):
            calls.append(1)
            if context["results"]:
                return {"answer": "tip"}
            return {"tool": "propose_engineer", "args": {"action": "spawn"}}

        def game(cmd, args):
            self.assertEqual(cmd, "audit")
            return {"recipes": {"iron-plate": {"machines": 4, "status": {"starved": 3}}}}

        a = agent.Agent(model)
        event = {"alert": "audit"}
        self.assertIn("starved", a.turn(event, CTX, game))
        self.assertIsNone(a.turn(event, CTX, game))
        self.assertFalse(calls)
        self.assertEqual(agent.Agent(model, True).turn(event, CTX, game), "tip")
        self.assertEqual(len(calls), 2)

    def test_solar_uses_solver_coordinates_and_ignores_model_entities(self):
        def game(cmd, args):
            self.assertEqual(cmd, "propose")
            self.assertEqual(args["action"], "solar")
            self.assertEqual(len(args["entities"]), 50)
            self.assertTrue(
                all(e["n"] in ("solar-panel", "substation", "accumulator") for e in args["entities"])
            )
            self.assertEqual(args["entities"][0]["x"], 109)
            return {"approval": "abc"}

        result = agent.proposal(
            "propose_solar", {"kw": 900, "x": 100, "y": 50, "entities": [{"n": "rocket-silo"}]}, game, CTX
        )
        self.assertEqual(result["approval"], "abc")

    def test_smelting_proposal_uses_rust_and_preserves_orientations(self):
        def game(cmd, args):
            self.assertEqual((cmd, args["action"]), ("propose", "iron-plate"))
            self.assertEqual(sum(e["n"] == "stone-furnace" for e in args["entities"]), 4)
            self.assertEqual({e["d"] for e in args["entities"] if e["n"] == "inserter"}, {4, 12})
            return {"approval": "abc", "missing_from_backpack": {"stone-furnace": 4}}

        result = agent.Agent().turn({"question": "block iron-plate 4 25 25"}, CTX, game)
        self.assertIn("stone-furnace", result)
        locked = {**CTX, "unlocked": {}}
        reply = agent.Agent().turn({"question": "block iron-plate 4 25 25"}, locked, lambda *a: self.fail())
        self.assertIn("Research required", reply)

    def test_message_safe_for_lua(self):
        output = commander.chat("[gps=1,2]" + "⚙" * 600)
        self.assertNotIn("[", output)
        self.assertEqual(output, "(gps=1,2)" + "⚙" * 600)

    def test_explicit_api_uses_new_request(self):
        with (
            patch.object(provider, "api_key", return_value="fixture"),
            patch.object(provider, "fetch") as call,
        ):
            call.return_value = {"choices": [{"message": {"content": '{"answer":"ok"}'}}]}
            answer = provider.Model("api", "fixture")("test", {"question": "hello"})
            self.assertEqual(answer, {"answer": "ok"})
            self.assertEqual(call.call_args.args, (provider.API + "/chat/completions",))
            self.assertEqual(
                set(call.call_args.kwargs["body"]), {"model", "store", "messages", "response_format"}
            )
            self.assertFalse(call.call_args.kwargs["body"]["store"])


class LoginTests(unittest.TestCase):
    def test_grant_and_rotation(self):
        with tempfile.TemporaryDirectory() as d:
            home = Path(d)
            path = home / "account.json"
            tokens = {
                "scope": provider.GRANT,
                "access_token": "sample",
                "refresh_token": "red",
                "expires_in": 30,
            }
            with self.assertRaises(provider.ProviderError):
                provider.store_tokens(path, {}, dict(tokens, scope="openid"))
            provider.store_tokens(path, {"client": "test", "sub": "one"}, tokens)
            self.assertEqual(path.stat().st_mode & 0o777, 0o600)
            with patch.object(
                provider,
                "exchange",
                return_value={"access_token": "two", "refresh_token": "blue", "expires_in": 500},
            ):
                self.assertEqual(provider.plan_token(home), "two")
            self.assertEqual(provider.load(path)["refresh_token"], "blue")
            with self.assertRaises(provider.ProviderError):
                provider.complete(
                    path, {"client": "other"}, {"client_id": "test", "code": "ignore"}, "n", "r", "v"
                )
            with (
                patch.object(provider, "exchange", return_value=dict(tokens, id_token="x")),
                patch.object(provider, "identity", return_value="another"),
                self.assertRaises(provider.ProviderError),
            ):
                provider.complete(path, provider.load(path), {"code": "ignore"}, "n", "r", "v")
            self.assertEqual(provider.load(path)["refresh_token"], "blue")

    def test_sse_requires_completion_and_never_uses_api_on_error(self):
        raw = b'data: {"type":"response.output_text.delta","delta":"hi"}\n\n'
        self.assertRaises(provider.ProviderError, provider.streamed, io.BytesIO(raw))
        self.assertEqual(provider.streamed(io.BytesIO(raw + b'data: {"type":"response.completed"}\n')), "hi")
        with (
            patch.object(provider, "plan_token", side_effect=provider.ProviderError),
            patch.object(provider, "api_key") as key,
        ):
            self.assertRaises(provider.ProviderError, provider.Model, "plan")
            key.assert_not_called()

    def test_auth_request_headers_and_endpoints(self):
        with patch.object(provider.http.client, "HTTPSConnection") as factory:
            conn = factory.return_value
            conn.getresponse.return_value.status = 200
            with provider.request(provider.API + "/responses", token="fixture", body={"stream": True}):
                pass
            method, path, _, headers = conn.request.call_args.args
            self.assertEqual((method, path), ("POST", "/v1/responses"))
            self.assertEqual(set(headers), {"Authorization", "Content-Type"})
            with self.assertRaises(provider.ProviderError), provider.request("https://example.org/"):
                pass


class TransportTests(unittest.TestCase):
    def test_mtls_to_real_go_udp_relay(self):
        exe = agent.ROOT / "dist/relay-test"
        self.assertTrue(exe.exists(), "Build the native relay-test binary first")
        with (
            tempfile.TemporaryDirectory() as d,
            socket.create_server(("127.0.0.1", 0)) as server,
            socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as game,
        ):
            directory = Path(d) / "private"
            pairing.generate(directory, "127.0.0.1", server.getsockname()[1])
            tls = pairing.tls_context(directory)
            self.assertEqual(tls.verify_mode, ssl.CERT_REQUIRED)
            server.settimeout(8)
            game.bind(("127.0.0.1", 0))
            game.settimeout(5)
            with subprocess.Popen(
                [exe, "-pair", directory / "pair", "-udp", str(game.getsockname()[1])],
                stderr=subprocess.DEVNULL,
            ) as relay:
                try:
                    raw, _ = server.accept()
                    raw.settimeout(5)
                    with tls.wrap_socket(raw, server_side=True) as conn, conn.makefile("rwb") as stream:
                        self.assertEqual(conn.version(), "TLSv1.3")
                        self.assertTrue(conn.getpeercert())
                        from concurrent.futures import ThreadPoolExecutor

                        with ThreadPoolExecutor(max_workers=1) as pool:
                            tunnel = commander.Tunnel(stream)
                            future = pool.submit(tunnel.call, "poll", {})
                            packet, peer = game.recvfrom(65535)
                            head, body = packet.split(b"\n", 1)
                            self.assertEqual(json.loads(body)["cmd"], "poll")
                            session = head.split()[1].decode()
                            data = {"session": session, "event": {"question": "help"}}
                            reply = json.dumps({"ok": True, "data": data}).encode()
                            game.sendto(head + b" 1\n" + reply, peer)
                            self.assertEqual(future.result(timeout=5), data)
                finally:
                    relay.terminate()
                    relay.wait(timeout=5)

    def test_reject_public_bind(self):
        self.assertRaises(ValueError, pairing.check_address, "0.0.0.0")
        self.assertRaises(ValueError, pairing.check_address, "8.8.8.8")


if __name__ == "__main__":
    unittest.main()
