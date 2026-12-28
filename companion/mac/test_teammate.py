"""Teammate contract, user intent and release checks."""

import json
import re
import unittest

import agent
import commander

WORLD = {
    "surface": "nauvis",
    "teammate": {
        "available": True,
        "delivery": True,
        "ip": "not-a-fact",
        "stage": "waiting",
        "missing": {"coal": 10},
    },
    "unlocked": dict.fromkeys(agent.UNLOCKS, True),
}


class TeammateTests(unittest.TestCase):
    def test_orders_are_bounded_and_do_not_passthrough(self):
        for action in agent.WORK_ACTIONS:
            with self.subTest(action=action):
                args = {
                    "action": action,
                    "item": "coal",
                    "count": 1,
                    "cheats": True,
                    "xyz": "no",
                    "entities": [{"name": "free"}],
                }

                def game(cmd, order, action=action):
                    self.assertEqual(cmd, "propose")
                    expected = {"action": action, "item": "coal", "count": 1}
                    if action in ("line", "row"):
                        expected["mode"] = "hand"
                    self.assertEqual(order, expected)
                    return {"approval": True}

                self.assertTrue(agent.proposal("propose_work", args, game, WORLD)["approval"])
        for action, count in [
            ("line", 7),
            ("row", 7),
            ("craft", 0),
            ("fetch", True),
            ("teleport", 1),
            ("give", 5),
            ("belt", 501),
        ]:
            with self.assertRaises(ValueError):
                agent.proposal(
                    "propose_work",
                    {"action": action, "item": "iron-plate", "count": count},
                    lambda *a: self.fail(),
                    WORLD,
                )

    def test_local_shortcuts(self):
        def game(cmd, order):
            self.assertEqual(cmd, "propose")
            self.assertEqual(
                order,
                {"action": "line", "mode": "bots", "item": "iron-gear-wheel", "count": 2, "x": 35, "y": -12},
            )
            return {"error": "robots"}

        self.assertIn(
            "robots", agent.Agent().turn({"question": "bots line iron-gear-wheel 2 35 -12"}, WORLD, game)
        )
        self.assertIn(
            "approve",
            agent.Agent().turn({"question": "craft iron-gear-wheel 3"}, WORLD, lambda *a: {"approval": True}),
        )
        self.assertNotIn("not-a-fact", json.dumps(agent.context(WORLD)))

    def test_improve_power_requires_local_approval(self):
        calls = []

        def game(cmd, args):
            calls.append(cmd)
            if cmd == "power":
                return {"budget": {"use_w": 1000, "generators": {}}, "sample": {"boilers_no_fuel": 1}}
            if cmd == "audit":
                return {"recipes": {}}
            if cmd == "supplies":
                return {"chests": {"coal": 4, "secret": 6}, "engineer": []}
            self.assertEqual((cmd, args), ("propose", {"action": "refuel", "item": "coal", "count": 4}))
            return {"approval": True, "missing": {}, "headers": "not-a-fact"}

        def model(prompt, context):
            self.assertNotIn("not-a-fact", json.dumps(context))
            self.assertNotIn("secret", json.dumps(context))
            if len(calls) == 2:
                return {"tool": "supplies", "args": {"items": ["coal"]}}
            if len(calls) == 3:
                return {"tool": "propose_work", "args": {"action": "refuel", "item": "coal", "count": 4}}
            if len(context["results"]) == 4:
                self.assertTrue(context["results"][-1]["result"]["awaiting_local_approval"])
                return {"tool": "propose_engineer", "args": {"action": "stop"}}
            self.assertIn("error", context["results"][-1]["result"])
            return {"answer": "Approve the coal delivery."}

        self.assertIn("Approve", agent.Agent(model).turn({"question": "Improve my factory"}, WORLD, game))
        self.assertEqual(calls, ["power", "audit", "supplies", "propose"])

    def test_optimize_always_requests_a_real_project(self):
        world = {**WORLD, "teammate": {"autonomous": True, "connected_lines": True}}
        proposals = []

        def game(cmd, args):
            self.assertEqual(cmd, "propose")
            proposals.append(args)
            return {"approval": True, "missing": {"iron-plate": 8}}

        bot = agent.Agent(lambda *a: self.fail("An explicit shortcut cannot end with advice."))
        for text in (
            "optimize",
            "Optimize my production!",
            "Optimise my production!",
            "Improve my factory",
            "Оптимизируй моё производство",
            "Улучши фабрику",
        ):
            answer = bot.turn({"question": text}, world, game)
            self.assertIn("8 iron-plate", answer)
            self.assertEqual(proposals[-1], {"action": "optimize"})
        bot.turn({"question": "bots optimize electronic-circuit"}, world, game)
        self.assertEqual(proposals[-1], {"action": "optimize", "mode": "bots", "item": "electronic-circuit"})
        for text in (
            "How do I optimize my production?",
            "Do not optimize",
            "Как оптимизировать производство?",
        ):
            self.assertIsNone(agent.optimization_command(text.lower().strip("?"), game, agent.context(world)))
        self.assertEqual(len(proposals), 7)
        self.assertIn(
            "Не нашёл", bot.turn({"question": "Оптимизируй"}, world, lambda *a: {"error": "healthy"})
        )

    def test_floor_and_preview_are_read_only(self):
        def game(cmd, args):
            if cmd == "factory_floor":
                self.assertEqual(args, {"items": ["inserter"]})
                return {
                    "machines": 2,
                    "private": "not-a-fact",
                    "networks": [{"construction": 20, "stock": {"inserter": 3, "private": 4}}],
                    "stock": {
                        "outputs": {"inserter": 1, "private": 4},
                        "belts": {"inserter": 2},
                        "chests": [],
                    },
                    "repairs": [
                        {
                            "product": "iron-gear-wheel",
                            "x": 1,
                            "secret": "not-a-fact",
                            "inputs": {"iron-plate": 2},
                        }
                    ],
                }
            self.assertEqual(cmd, "preview_optimization")
            self.assertEqual(args, {"action": "optimize", "mode": "bots"})
            return {"approval": True, "need": {"transport-belt": 28}, "robots": True, "private": "not-a-fact"}

        ctx = agent.context({"teammate": {"autonomous": True}})
        floor = agent.facts("factory_floor", {"items": ["inserter"], "action": "stop"}, game, ctx)
        self.assertNotIn("private", json.dumps(floor))
        self.assertNotIn("not-a-fact", json.dumps(floor))
        self.assertEqual(floor["networks"][0]["construction"], 20)
        self.assertEqual(floor["stock"]["outputs"]["inserter"], 1)
        preview = agent.facts("preview_optimization", {"mode": "bots", "approve": True}, game, ctx)
        self.assertFalse(preview["awaiting_local_approval"])
        self.assertEqual(preview["need"]["transport-belt"], 28)
        self.assertNotIn("private", json.dumps(preview))
        with self.assertRaises(ValueError):
            agent.facts("factory_floor", {"items": ["inserter"] * 13}, game, ctx)

    def test_model_optimization_bounds_and_approval(self):
        world = {**WORLD, "teammate": {"autonomous": True, "connected_lines": True}}
        calls = []

        def game(cmd, args):
            self.assertEqual(cmd, "propose")
            self.assertEqual(args, {"action": "optimize", "item": "electronic-circuit"})
            calls.append(args)
            return {
                "repair": True,
                "approval": True,
                "robots": True,
                "product": "electronic-circuit",
                "targets": 3,
                "private": "not-a-fact",
                "manufacture": {"transport-belt": 10},
            }

        def model(prompt, data):
            self.assertNotIn("not-a-fact", json.dumps(data))
            results = data["results"]
            if not results:
                return {
                    "tool": "propose_optimization",
                    "args": {"item": "electronic-circuit", "cheats": True, "approve": True},
                }
            r = results[0]["result"]
            self.assertTrue(r["robot_build"] and r["repair"] and r["awaiting_local_approval"])
            self.assertEqual(r["manufacture"], {"transport-belt": 10})
            self.assertEqual(r["targets"], 3)
            if len(results) == 1:
                return {"tool": "propose_optimization", "args": {}}
            self.assertIn("error", results[-1]["result"])
            return {"answer": "Plan listo para revisar."}

        self.assertIn("Plan", agent.Agent(model).turn({"question": "Optimiza los circuitos."}, world, game))
        self.assertEqual(len(calls), 1)
        for args in ({"item": "a b"}, {"mode": "instant"}):
            with self.assertRaises(ValueError):
                agent.proposal("propose_optimization", args, game, agent.context(world))
        with self.assertRaises(ValueError):
            agent.proposal("propose_optimization", {}, game, agent.context(WORLD))

    def test_connected_lines_in_multilingual_chat(self):
        world = {**WORLD, "teammate": {"connected_lines": True, "stage": "testing", "action": "line"}}
        question = "Построй линию электронных схем с питанием и лентами."
        reply = "План готов. Для подтверждения напиши «одобряю»."
        work = {"action": "line", "item": "electronic-circuit", "count": 1}

        def game(cmd, args):
            self.assertEqual((cmd, args), ("propose", {**work, "mode": "hand"}))
            return {
                "approval": True,
                "connected": True,
                "feeds": {"copper-plate": 2, "iron-plate": 1, "private note": 9},
                "need": {"transport-belt": 36},
                "private": "do not send",
            }

        def model(prompt, data):
            self.assertIn("language of the player's latest message", prompt)
            self.assertTrue(data["factory"]["teammate"]["connected_lines"])
            self.assertEqual(data["factory"]["teammate"]["stage"], "testing")
            self.assertNotIn("private", json.dumps(data))
            if data["question"] != question:
                self.assertEqual(data["history"], [(question, reply)])
                return {"answer": "Se necesitan dos placas."}
            if not data["results"]:
                return {"tool": "propose_work", "args": work}
            result = data["results"][0]["result"]
            self.assertTrue(result["connected_line_planned"] and result["awaiting_local_approval"])
            self.assertEqual(result["feeds"], {"copper-plate": 2, "iron-plate": 1})
            self.assertEqual(result["need"], {"transport-belt": 36})
            return {"answer": reply}

        bot = agent.Agent(model)
        self.assertEqual(commander.chat(bot.turn({"question": question}, world, game)), reply)
        self.assertEqual(
            bot.turn({"question": "¿Cuántas placas de cobre hacen falta?"}, world, game),
            "Se necesitan dos placas.",
        )
        self.assertFalse(agent.context(WORLD)["teammate"]["connected_lines"])
        self.assertEqual(commander.chat("я" * 500), "я" * 500)
        self.assertEqual(commander.chat("Привет [gps=1,2]"), "Привет (gps=1,2)")

    def test_russian_local_shortcuts(self):
        def game(cmd, args):
            self.assertEqual((cmd, args), ("propose", {"action": "follow"}))
            return {"approval": True}

        bot = agent.Agent()
        self.assertIn("одобряю", bot.turn({"question": "Следуй за мной!"}, WORLD, game))
        self.assertIn("стоп", bot.turn({"question": "ПОМОЩЬ"}, WORLD, game))
        self.assertIn("4 iron-plate", agent.review({"error": "feeds", "feeds": {"iron-plate": 4}}))

    def test_mod_english_and_attribution(self):
        mod = agent.ROOT / "mod/factorio_ai_bridge"
        meta = json.loads((mod / "info.json").read_text())
        self.assertEqual(meta["author"], "Vladislav Lupanov")
        for path in mod.rglob("*"):
            if path.suffix in {".lua", ".cfg", ".json"}:
                self.assertIsNone(
                    re.search(r"[\u3000-\u9fff\uf900-\ufaff\uff00-\uffef]", path.read_text()), str(path)
                )
        self.assertEqual(commander.chat("Привет! \u4e2d"), "Привет! \u4e2d")
        self.assertNotIn("approve CODE", (mod / "control.lua").read_text())
