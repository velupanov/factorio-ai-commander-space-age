"""Synthetic tool, progress and speed tests. Never call a remote service."""

import io
import json
import unittest
from unittest.mock import Mock, call, patch

import agent
import commander
import field_tools
import provider

WORLD = {
    "surface": "nauvis",
    "x": 0,
    "y": 0,
    "world_view": True,
    "turret_service": True,
    "map_pins": True,
    "blueprints": {"editable": True, "circuits": True, "slots": []},
}
CTX = agent.context(WORLD)


class FieldToolsTests(unittest.TestCase):
    def test_find_mark_and_connect(self):
        target = {"x": -20.5, "y": 32, "id": 724}
        pin = {"op": "add", "x": -20.5, "y": 32, "label": "Западный огнемёт"}
        turns = iter(
            [
                {"tool": "turret_scan", "args": {"radius": 75}},
                {"tool": "map_pin", "args": pin},
                {"tool": "propose_turrets", "args": target},
                {"answer": "Отметил #2 и начал подключение."},
            ]
        )
        history = []

        def model(prompt, data):
            history.append(json.dumps(data, ensure_ascii=False))
            return next(turns)

        game = Mock(
            side_effect=[
                {
                    "rows": [
                        {
                            **target,
                            "name": "flamethrower-turret",
                            "connected": False,
                            "owner": "private",
                            "fuel": "private",
                            "buffer": 0,
                        },
                        {"name": "other", "x": 0, "y": 8},
                    ],
                    "total": 1,
                    "ready": 0,
                },
                {**pin, "id": 2, "host": "private"},
                {"started": True, "targets": 1, "queued": 1, "private": "private"},
            ]
        )
        reply = agent.Agent(model).turn({"question": "Отметь западный огнемёт и подключи его"}, WORLD, game)
        self.assertIn("#2", reply)
        self.assertEqual(
            game.call_args_list,
            [
                call("turret_scan", {"radius": 75}),
                call("map_pin", pin),
                call("propose", {"action": "blueprint", "op": "connect", **target}),
            ],
        )
        self.assertNotIn("private", history[-1])
        self.assertIn('"started": true', history[-1])
        self.assertIn('"connected": false', history[-1])

    def test_explicit_placement_only(self):
        game = Mock(return_value={"started": True})
        for tool, args in (
            ("propose_build", {"entities": [{"name": "laser-turret", "x": 0, "y": 0}]}),
            ("propose_blueprint", {"op": "build", "draft": 2}),
            ("propose_blueprint", {"op": "direct", "draft": "latest"}),
            ("propose_blueprint", {"op": "help_all"}),
        ):
            ctx = {**CTX, "blueprints": {**CTX["blueprints"], "ghosts": {}}}
            agent.proposal(tool, args, game, ctx)
            normal = game.call_args.args[1]
            self.assertNotIn("connect", normal)
            agent.proposal(tool, {**args, "connect": False}, game, ctx)
            self.assertEqual(game.call_args, call("propose", {**normal, "connect": False}))
            with self.assertRaises(ValueError):
                agent.proposal(tool, {**args, "connect": "false"}, self.fail, ctx)

    def test_limited_scope(self):
        pin = {"op": "add", "x": 10, "y": 12}
        for args in (
            {**pin, "x": False},
            {**pin, "label": "[NO_AI]"},
            {**pin, "label": "Ю" * 49},
            {**pin, "label": "\n"},
            {**pin, "surface": 2},
            {"op": "remove", "id": True},
            {"op": "clear", "id": 1},
            {"op": "remove", "tag_number": 2},
        ):
            with self.assertRaises(ValueError):
                field_tools.change(args, self.fail, CTX)
        with self.assertRaises(ValueError):
            field_tools.change(pin, self.fail, {})
        for bad_target in (
            {"x": 4},
            {"y": False},
            {"x": float("inf"), "y": 0},
            {"offset": 4},
            {"id": False},
            {"radius": 257},
            {"name": "gun-turret"},
            {"action": "redesign"},
        ):
            with self.assertRaises(ValueError):
                agent.proposal("propose_turrets", bad_target, self.fail, CTX)
        with self.assertRaises(ValueError):
            agent.proposal("propose_turrets", {}, self.fail, {})
        with self.assertRaises(ValueError):
            agent.facts("map_pins", {"offset": -1}, self.fail, CTX)
        with self.assertRaises(ValueError):
            agent.facts("map_pin", pin, self.fail, CTX)

    def test_shortcuts_offline(self):
        pin = {"x": -77.5, "y": 19, "id": 12, "label": "Чёрное золото"}
        game = Mock(
            side_effect=[
                pin,
                {"total": 1, "rows": [pin], "next_offset": 32},
                {"removed": 1},
                {"removed": 2},
                {"ready": 1, "total": 3},
                {"started": True, "targets": 2},
            ]
        )
        bot = agent.Agent()

        def ask(text):
            return bot.turn({"question": text}, WORLD, game)

        self.assertIn("#12", ask("метка -77.5 19 Чёрное золото"))
        self.assertIn("Чёрное золото", ask("метки"))
        self.assertIn("1", ask("сними метку #12"))
        self.assertIn("2", ask("unpin all"))
        self.assertIn("1 of 3", ask("turrets check"))
        self.assertIn("2", ask("turrets connect -10.5 32"))
        self.assertEqual(
            game.call_args_list,
            [
                call("map_pin", {"op": "add", "x": -77.5, "y": 19, "label": "Чёрное золото"}),
                call("map_pins", {"offset": 0}),
                call("map_pin", {"op": "remove", "id": 12}),
                call("map_pin", {"op": "clear"}),
                call("turret_scan", {}),
                call("propose", {"action": "blueprint", "op": "connect", "x": -10.5, "y": 32}),
            ],
        )
        self.assertIsNone(field_tools.shortcut("Метка с нефтью где?", self.fail, CTX))

    def test_audit_cannot_mark(self):
        model = Mock(side_effect=[{"tool": "map_pin", "args": {"op": "clear"}}, {"answer": "tip"}])
        model.window = 128000
        with (
            patch.object(agent, "facts", return_value={}),
            patch.object(agent, "factory_tip", return_value="tip"),
        ):
            self.assertEqual(agent.Agent(model, True).turn({"alert": "audit"}, WORLD, self.fail), "tip")


class SpeedTests(unittest.TestCase):
    def events(self, tier):
        events = [
            {"type": "response.created"},
            {"type": "response.in_progress"},
            {
                "type": "response.output_item.added",
                "item": {"type": "reasoning", "encrypted_content": "private"},
            },
            {"type": "response.reasoning_summary_text.delta", "delta": "private"},
            {"type": "response.output_text.delta", "delta": '{"answer":"ok"}'},
            {"type": "response.completed", "response": {"service_tier": tier, "metadata": {"ip": "private"}}},
        ]
        return io.BytesIO(b"".join(b"data: " + json.dumps(e).encode() + b"\n" for e in events))

    def test_fast_attempt_confirmed_or_downgraded(self):
        info = {"slug": provider.ASTRA, "visibility": "list", "service_tiers": [{"id": "priority"}]}
        with (
            patch.object(provider, "fetch", return_value={"models": [info]}),
            patch.object(provider, "plan_token", return_value="fixture"),
            patch.object(provider, "request") as post,
        ):
            model = provider.Model("plan")
            for requested, actual, expected in (
                ("fast", "priority", "fast"),
                ("fast", "default", "normal"),
                ("normal", "default", "normal"),
                ("fast", None, "requested"),
            ):
                post.return_value.__enter__.return_value = self.events(actual)
                tunnel = Mock()
                tunnel.call.return_value = {"active": True}
                run = commander.TurnProgress(tunnel, {"turn_id": 77, "tier": requested}, model)
                run.phase("context")
                self.assertEqual(run("fixture", {"question": "test"}), {"answer": "ok"})
                record = post.call_args.kwargs["body"]
                self.assertEqual(record.get("service_tier"), "priority" if requested == "fast" else None)
                self.assertEqual(record["reasoning"], {"effort": "high"})
                self.assertNotIn("turn_id", record)
                stages = [args.args[1] for args in tunnel.call.call_args_list]
                self.assertEqual(
                    [s["phase"] for s in stages],
                    ["context", "request", "processing", "reasoning", "writing", "received"],
                )
                self.assertEqual(
                    stages[-1], {"turn_id": 77, "step": 1, "phase": "received", "tier": expected}
                )
                self.assertNotIn("private", json.dumps(stages))
                run.game("map_pin", {"op": "clear"})
                self.assertEqual(tunnel.call.call_args, call("map_pin", {"op": "clear", "turn_id": 77}))
            info["service_tiers"] = []
            normal = provider.Model("plan")
            post.return_value.__enter__.return_value = self.events("default")
            normal("fixture", {"question": "test"}, fast=True)
            self.assertNotIn("service_tier", post.call_args.kwargs["body"])

    def test_cancellation_and_compaction(self):
        tunnel = Mock()
        tunnel.call.side_effect = [{"active": True}, {"active": False}]
        run = commander.TurnProgress(tunnel, {"turn_id": 9, "tier": "normal"}, Mock())
        run("summary", {"summary_tokens": 100})
        self.assertEqual(
            tunnel.call.call_args,
            call("answer_status", {"turn_id": 9, "phase": "compact", "step": 0, "tier": "normal"}),
        )
        with self.assertRaises(commander.CancelledTurn):
            run.game("propose", {"action": "blueprint"})
        self.assertEqual(tunnel.call.call_count, 2)

    def test_only_explicit_tier_rejection_retries_on_same_backend(self):
        with (
            patch.object(provider, "api_key", return_value="fixture"),
            patch.object(provider.http.client, "HTTPSConnection") as conn,
        ):
            refused = Mock(status=400)
            refused.read.return_value = b'{"error":{"param":"service_tier"}}'
            success = Mock(status=200)
            success.read.return_value = json.dumps(
                {"choices": [{"message": {"content": '{"answer":"ok"}'}}]}
            ).encode()
            conn.return_value.getresponse.side_effect = [refused, success, Mock(status=429)]
            model = provider.Model("api")
            progress = Mock()
            self.assertEqual(
                model("fixture", {"question": "test"}, fast=True, progress=progress), {"answer": "ok"}
            )
            progress.assert_any_call("request", "normal")
            with self.assertRaises(provider.ProviderError):
                model("fixture", {"question": "test"}, fast=True)
            sent = [
                json.loads(c.args[2]).get("service_tier") for c in conn.return_value.request.call_args_list
            ]
            self.assertEqual(sent, ["priority", None, "priority"])

    def test_api_opt_in_only(self):
        reply = {"choices": [{"message": {"content": '{"answer":"ok"}'}}], "service_tier": "priority"}
        with (
            patch.object(provider, "api_key", return_value="fixture"),
            patch.object(provider, "fetch", return_value=reply) as post,
        ):
            model = provider.Model("api")
            callback = Mock()
            model("fixture", {"question": "test"}, fast=True, progress=callback)
            self.assertEqual(post.call_args.kwargs["body"]["service_tier"], "priority")
            callback.assert_called_once_with("received", "fast")
            model("fixture", {"question": "test"})
            self.assertNotIn("service_tier", post.call_args.kwargs["body"])
