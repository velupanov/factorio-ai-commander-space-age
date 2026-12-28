"""Map inspection and recommendations never grant remote permission to start jobs."""

import unittest

import agent

WORLD = {
    "surface": "nauvis",
    "surface_index": 1,
    "world_view": True,
    "teammate": {
        "autonomous": True,
        "field_repairs": True,
        "stage": "traveling",
        "site_x": 777.5,
        "site_y": -130.5,
    },
}
SITE = {"surface": 1, "x": 777.5, "y": -130.5}


class FieldRepairTests(unittest.TestCase):
    def test_exact_target_and_distance_shortcuts(self):
        requests = []

        def game(cmd, args):
            self.assertEqual(cmd, "propose")
            requests.append(args)
            return {"approval": True, "distance": 650, "site_x": 777.5, "site_y": -130.5}

        bot = agent.Agent(lambda *_: self.fail())
        for text in ("Optimize 777.5 -130.5", "fix at (777.5, -130.5)", "Почини 777.5, -130.5"):
            answer = bot.turn({"question": text}, WORLD, game)
            self.assertIn("777.5", answer)
            self.assertEqual(requests[-1], {"action": "optimize", **SITE})
        for text in ("optimize distant", "Оптимизируй вдали"):
            bot.turn({"question": text}, WORLD, game)
            self.assertEqual(requests[-1], {"action": "optimize", "surface": 1, "distant": True})
        bot.turn({"question": "Optimize 1000001 3"}, WORLD, game)
        self.assertEqual(len(requests), 5)

    def test_no_implicit_downgrade_and_only_current_surface(self):
        ctx = agent.context(WORLD)
        self.assertEqual(ctx["teammate"]["stage"], "traveling")
        for args in (
            {"x": 1},
            {"y": 12},
            {**SITE, "x": True},
            {**SITE, "surface": 2},
            {**SITE, "x": float("inf")},
            {**SITE, "distant": True},
            {"distant": "yes"},
        ):
            with self.assertRaises(ValueError):
                agent.proposal("propose_optimization", args, self.fail, ctx)
            with self.assertRaises(ValueError):
                agent.facts("preview_optimization", args, self.fail, ctx)
        with self.assertRaises(ValueError):
            agent.proposal("propose_optimization", SITE, self.fail, {"teammate": {"autonomous": True}})
        with self.assertRaises(ValueError):
            agent.facts("approve", {}, self.fail, ctx)

    def test_blocked_sites_advance_in_batches_but_an_exact_target_never_changes(self):
        self.check_blocked_sites("preview_optimization")
        self.check_blocked_sites("propose")

    def check_blocked_sites(self, command):
        calls = []

        def game(name, args):
            self.assertEqual(name, command)
            calls.append(args)
            if len(calls) <= 2:
                return {"error": "searching", "next_site": 4 * len(calls)}
            return {"site_x": 14.5, "site_y": 245.5, "approval": name == "propose"}

        def run(args):
            if command == "propose":
                return agent.proposal("propose_optimization", args, game, WORLD)
            return agent.facts("preview_optimization", args, game, WORLD)

        result = run({"item": "landfill", "mode": "hand", "site_offset": 28})
        self.assertEqual(result["site_x"], 14.5)
        self.assertNotIn("site_offset", calls[0])
        self.assertEqual(calls[1], {**calls[0], "distant": True, "surface": 1, "site_offset": 4})
        self.assertEqual(calls[2], {**calls[1], "site_offset": 8})
        calls.clear()
        run(SITE)
        self.assertEqual(calls, [{"action": "optimize", **SITE}])

    def test_distant_advice_and_follow_up_are_bound_to_one_site(self):
        calls = []

        def game(name, args):
            calls.append(name)
            if name == "repair_sites":
                self.assertEqual(args, {"offset": 0, "item": "iron-gear-wheel"})
                return {
                    "total": 1,
                    "rows": [
                        {
                            **SITE,
                            "product": "iron-gear-wheel",
                            "distance": 650,
                            "name": "assembling-machine-1",
                            "reason": "missing inputs",
                            "ip": "private",
                        }
                    ],
                }
            self.assertEqual(args, {"action": "optimize", "item": "iron-gear-wheel", **SITE})
            return {
                "site_x": 777.5,
                "site_y": -130.5,
                "distance": 650,
                "pack": {"inserter": 3, "private note": 2},
                "client": "private",
                "approval": name == "propose",
            }

        def model(prompt, data):
            self.assertIn("repair_sites", prompt)
            results = data["results"]
            self.assertNotIn("private", str(results))
            task = {**SITE, "item": "iron-gear-wheel", "approve": True, "teleport": True}
            if data["question"] == "Please do that.":
                self.assertIn("777.5", str(data["history"]))
                if not results:
                    return {"tool": "propose_optimization", "args": task}
                self.assertTrue(results[-1]["result"]["awaiting_local_approval"])
                return {"answer": "Review the selected machine."}
            if not results:
                return {"tool": "repair_sites", "args": {"item": "iron-gear-wheel", "approve": True}}
            if len(results) == 1:
                self.assertEqual(results[0]["result"]["rows"][0]["x"], 777.5)
                return {"tool": "preview_optimization", "args": task}
            self.assertFalse(results[-1]["result"]["awaiting_local_approval"])
            self.assertEqual(results[-1]["result"]["pack_at_departure"], {"inserter": 3})
            return {"answer": "The gear assembler at 777.5, -130.5 can be repaired."}

        bot = agent.Agent(model)
        bot.turn({"question": "What could you do at our far outpost?"}, WORLD, game)
        self.assertEqual(calls, ["repair_sites", "preview_optimization"])
        bot.turn({"question": "Please do that."}, WORLD, game)
        self.assertEqual(calls, ["repair_sites", "preview_optimization", "propose"])
