"""Destructive work is never an implicit side effect of optimize or advice."""

import unittest

import agent

CTX = {
    "surface": "nauvis",
    "surface_index": 1,
    "world_view": True,
    "teammate": {"autonomous": True, "field_repairs": True, "redesign": True},
}
TARGET = {"x": -153.5, "y": 448.5, "surface": 1}


class RedesignTests(unittest.TestCase):
    def test_shortcuts_are_separate_and_pin_coordinates(self):
        requests = []

        def game(name, args):
            self.assertEqual(name, "propose")
            requests.append(args)
            return {"approval": True}

        bot = agent.Agent(lambda *_: self.fail())
        examples: list[tuple[str, dict]] = [
            ("redesign", {}),
            ("redesign row -153.5 448.5", {"strategy": "row", **TARGET}),
            ("redesign my production line", {}),
            ("redesign distant", {"distant": True, "surface": 1}),
            ("redesign upgrade iron-gear-wheel", {"strategy": "upgrade", "item": "iron-gear-wheel"}),
            ("redesign expand at -153.5, 448.5", {"strategy": "expand", **TARGET}),
            ("Перестрой линию -153.5 448.5", TARGET),
            ("redesign capacity upgrade -153.5 448.5", {"strategy": "upgrade", "capacity": True, **TARGET}),
        ]
        for text, args in examples:
            bot.turn({"question": text}, CTX, game)
            self.assertEqual(requests[-1], {"action": "redesign", **args})
        bot.turn({"question": "optimize"}, CTX, game)
        self.assertEqual(requests[-1], {"action": "optimize"})
        self.assertIsNone(agent.local_command("redesign?", self.fail, CTX))

    def test_no_remote_demolition_or_bypass(self):
        for args in [
            {"x": 0},
            {**TARGET, "surface": 2},
            {"mode": "bots"},
            {"entities": [{"name": "rocket-silo"}]},
            {"strategy": "remove"},
            {"approve": True},
            {"area": [-100, -100, 100, 100]},
            {"capacity": "yes"},
        ]:
            with self.assertRaises(ValueError):
                agent.proposal("propose_redesign", args, self.fail, CTX)
            with self.assertRaises(ValueError):
                agent.facts("preview_redesign", args, self.fail, CTX)
        with self.assertRaises(ValueError):
            agent.proposal("propose_redesign", {}, self.fail, {"teammate": {"autonomous": True}})
        with self.assertRaises(ValueError):
            agent.proposal(
                "propose_work", {"action": "redesign", "item": "iron-plate", "count": 1}, self.fail, CTX
            )
        with self.assertRaises(ValueError):
            agent.facts("approve", {}, self.fail, CTX)

    def test_suggestion_and_followup_are_private_and_bound_to_review(self):
        calls = []

        def game(name, args):
            self.assertEqual(args, {"action": "redesign", "strategy": "balance", **TARGET})
            calls.append(name)
            return {
                "approval": name == "propose",
                "strategy": "balance",
                "moves": [
                    {
                        **TARGET,
                        "old": "assembling-machine-1",
                        "new": "assembling-machine-2",
                        "item": "copper-cable",
                        "address": "private",
                    }
                ],
                "before_rate": 0.67,
                "after_rate": 1,
                "reuse": {"assembling-machine-1": 1, "private note": 2},
                "client": "private",
            }

        def model(prompt, data):
            self.assertIn("preview_redesign", prompt)
            self.assertTrue(data["factory"]["teammate"]["redesign"])
            review = data["question"] == "Please redesign it."
            if not data["results"]:
                return {
                    "tool": "propose_redesign" if review else "preview_redesign",
                    "args": {**TARGET, "strategy": "balance"},
                }
            result = data["results"][-1]["result"]
            self.assertNotIn("private", str(result))
            self.assertEqual(result["moves"][0]["x"], -153.5)
            self.assertEqual(result["reuse"], {"assembling-machine-1": 1})
            self.assertEqual(result["after_rate"], 1)
            self.assertEqual(result["awaiting_local_approval"], review)
            return {"answer": "Check the proposal." if review else "A tier swap would help."}

        bot = agent.Agent(model)
        bot.turn({"question": "Would moving the existing machines help?"}, CTX, game)
        self.assertEqual(calls, ["preview_redesign"])
        bot.turn({"question": "Please redesign it."}, CTX, game)
        self.assertEqual(calls, ["preview_redesign", "propose"])
