"""Surface-wide inventory, shared blueprints and local approval boundaries."""

import unittest
from unittest import mock

import agent

WORLD = {
    "surface": "nauvis",
    "surface_index": 1,
    "world_view": True,
    "catalog": {
        "chests_count": 1,
        "chests": {"iron-plate": 8, "private message": 1},
        "other_surfaces": [{"surface": 3, "chests": {"steel-plate": 5}, "client": "private"}],
        "samples": [
            {"group": "chests", "name": "iron-chest", "item": "iron-plate", "x": 1340, "label": "private"}
        ],
    },
    "blueprints": {
        "auto": True,
        "slots": [{"slot": 4, "total": 3, "need": {"wooden-chest": 3}, "label": "private"}],
        "cursor": {"total": 3, "tags": {"private": "x"}},
    },
    "teammate": {
        "autonomous": True,
        "field_repairs": True,
        "selective_approval": True,
        "multitask": True,
        "recovery": True,
        "train_travel": True,
        "immortal": True,
        "tasks": [{"action": "fetch", "item": "iron-plate", "stage": "queued", "player_ip": "private"}],
    },
}


class StockTests(unittest.TestCase):
    def test_scoped_context_and_pages(self):
        ctx = agent.context(WORLD)
        self.assertNotIn("private", str(ctx))
        self.assertEqual(ctx["catalog"]["other_surfaces"][0]["chests"]["steel-plate"], 5)
        self.assertEqual(ctx["teammate"]["tasks"][0]["stage"], "queued")
        query = {"surface": 1, "offset": 40, "kind": "production", "item": "iron-gear-wheel"}

        def game(name, params):
            self.assertEqual((name, params), ("factory_lookup", query))
            return {
                "total": 122,
                "next_offset": 80,
                "rows": [
                    {
                        "x": 1340,
                        "eligible": True,
                        "name": "assembling-machine-1",
                        "recipe": "iron-gear-wheel",
                        "contents": {"iron-gear-wheel": 8},
                        "client": "private",
                    }
                ],
            }

        result = agent.facts("factory_lookup", query, game, ctx)
        self.assertEqual(result["next_offset"], 80)
        self.assertEqual(result["rows"][0]["contents"], {"iron-gear-wheel": 8})
        self.assertNotIn("private", str(result))
        for bad in [
            {"kind": "private"},
            {"approve": True},
            {"offset": True},
            {"surface": 0},
            {"item": "custom message"},
        ]:
            with self.assertRaises(ValueError):
                agent.facts("factory_lookup", bad, game, ctx)

    def test_return_items(self):
        def game(name, order):
            self.assertEqual((name, order), ("propose", {"action": "recover", "x": -1200.5, "y": 0}))
            return {"started": True}

        ctx = agent.context(WORLD)
        self.assertIn("принесу", agent.local_command("забери вещи -1200.5 0", game, ctx))
        self.assertTrue(ctx["teammate"]["immortal"] and ctx["teammate"]["train_travel"])
        self.assertEqual(agent.map_args("factory_lookup", {"kind": "corpses"}), {"kind": "corpses"})
        for args in ({"x": 0}, {"x": False, "y": 0}, {"approve": True}):
            with self.assertRaises(ValueError):
                agent.proposal("propose_recovery", args, game, ctx)

    def test_direct_and_queued(self):
        bot = agent.Agent()
        for text in (
            "fetch iron-plate 5",
            "следуй за мной",
            "follow",
            "optimize",
            "оптимизируй производство",
        ):
            msg = bot.turn(
                {"question": text}, WORLD, lambda *_: {"started": True, "pickup": {"iron-plate": 5}}
            )
            self.assertNotRegex(msg.lower(), r"approv|одобр|отмени")
        self.assertIn("Approve", agent.review({"approval": True, "review_reasons": ["clear"]}))
        self.assertIn("Queued", agent.review({"queued": 2}))
        self.assertIn("finish", agent.review({"started": True, "in_production": {"iron-plate": 2}}))
        self.assertTrue(agent.plan_facts({"approval": True}, True)["awaiting_local_approval"])
        self.assertFalse(agent.plan_facts({"started": True}, True)["awaiting_local_approval"])

    def test_blueprints(self):
        ctx = agent.context(WORLD)
        calls = []

        def game(cmd, args):
            self.assertEqual(cmd, "propose")
            calls.append(args)
            return {"started": True, "marked": 3}

        for op in ("mark", "build", "help", "on", "off"):
            agent.local_command("blueprint " + op, game, ctx)
            self.assertEqual(calls[-1], {"action": "blueprint", "op": op})
        agent.local_command("blueprint build -3 8 slot 4", game, ctx)
        self.assertEqual(calls[-1], {"action": "blueprint", "op": "build", "x": -3, "y": 8, "slot": 4})
        for bad in (
            {"op": "approve"},
            {"op": "mark", "slot": 7},
            {"op": "build", "x": 2},
            {"op": "help", "approve": True},
        ):
            with self.assertRaises(ValueError):
                agent.proposal("propose_blueprint", bad, game, ctx)
        with self.assertRaises(ValueError):
            agent.proposal("propose_blueprint", {"op": "build"}, game, {})

    def test_multiple_jobs_and_no_second_submission(self):
        calls = []

        def game(cmd, args):
            calls.append((cmd, args))
            return {
                "results": [{"started": True}, {"queued": 1}, {"approval": True, "review_reasons": ["clear"]}]
            }

        orders = [
            {"action": "fetch", "item": "steel-plate", "count": 1, "approve": True},
            {"action": "blueprint", "op": "build"},
            {"action": "optimize"},
        ]

        def model(prompt, data):
            rows = data["results"]
            if not rows:
                return {"tool": "propose_tasks", "args": {"orders": orders}}
            if len(rows) == 1:
                answers = rows[0]["result"]["orders"]
                self.assertTrue(answers[0]["started"])
                self.assertEqual(answers[1]["queued"], 1)
                self.assertTrue(answers[2]["awaiting_local_approval"])
                return {"tool": "propose_blueprint", "args": {"op": "mark"}}
            self.assertIn("error", rows[-1]["result"])
            return {"answer": "Done planning"}

        agent.Agent(model).turn({"question": "Take on my three jobs."}, WORLD, game)
        self.assertEqual(len(calls), 1)
        self.assertEqual(calls[0][0], "propose_tasks")
        self.assertNotIn("approve", str(calls))
        for invalid in [
            [],
            [{"action": "stop"}],
            orders * 11,
            [{"action": "blueprint", "op": "build", "slot": 2}],
        ]:
            with self.assertRaises(ValueError):
                agent.proposal("propose_tasks", {"orders": invalid}, game, agent.context(WORLD))

    def test_alert_is_read_only(self):
        calls = []

        def game(name, args):
            calls.append(name)
            return {
                "estimated_capacity_kw": 5,
                "full_load_kw": 9,
                "headroom_kw": -4,
                "additional_kw_for_15_percent_reserve": 6,
            }

        def model(prompt, data):
            if not data["results"]:
                return {"tool": "propose_blueprint", "args": {"op": "mark"}}
            return {"answer": "Check power."}

        with mock.patch.object(agent, "facts", return_value=game("power", {})):
            agent.Agent(model, proactive=True).turn({"alert": "low_power"}, WORLD, game)
        self.assertEqual(calls, ["power"])
