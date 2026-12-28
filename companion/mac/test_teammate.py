"""Teammate contract, user intent and release checks."""

import json
import re
import unittest

import agent
import commander

WORLD = {
    "surface": "nauvis",
    "teammate": {"available": True, "ip": "not-a-fact", "stage": "waiting", "missing": {"coal": 10}},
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
                    if action == "line":
                        expected["mode"] = "hand"
                    self.assertEqual(order, expected)
                    return {"approval": True}

                self.assertTrue(agent.proposal("propose_work", args, game, WORLD)["approval"])
        for action, count in [
            ("line", 7),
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

    def test_mod_english_and_attribution(self):
        mod = agent.ROOT / "mod/factorio_ai_bridge"
        meta = json.loads((mod / "info.json").read_text())
        self.assertEqual(meta["author"], "Vladislav Lupanov")
        for path in mod.rglob("*"):
            if path.suffix in {".lua", ".cfg", ".json"}:
                self.assertIsNone(
                    re.search(r"[\u3000-\u9fff\uf900-\ufaff\uff00-\uffef]", path.read_text()), str(path)
                )
        self.assertNotIn("\u4e2d", commander.chat("\u4e2d"))
        self.assertNotIn("approve CODE", (mod / "control.lua").read_text())
