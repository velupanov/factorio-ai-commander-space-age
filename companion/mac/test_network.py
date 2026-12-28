"""Privacy, edit scope and multi-step planning for single-player logistics."""

import json
import unittest
from unittest.mock import patch

import agent
import robonet

WORLD = {
    "surface": "nauvis",
    "x": 0,
    "y": 0,
    "world_view": True,
    "teammate": {"robonet": True, "selective_approval": True},
    "blueprints": {
        "editable": True,
        "cursor": {"total": 1},
        "slots": [{"slot": 4, "total": 1}],
        "label": "secret",
    },
}
CTX = agent.context(WORLD)


class NetworkTests(unittest.TestCase):
    def test_preview_keeps_raw_survey_local(self):
        calls = []

        def game(name, args):
            calls.append((name, args))
            if name == "robot_survey":
                return {"id": 5, "terrain": {"secret": 1}}
            return {
                "placements": 2,
                "ports": 1,
                "charging_kw": 4000,
                "need": {"roboport": 1},
                "requires_review": True,
                "secret": 1,
            }

        with patch.object(
            robonet, "solve", return_value=[["roboport", 1, 2], ["medium-electric-pole", 4.5, 2.5]]
        ) as solver:
            r = agent.facts("preview_network", {"op": "extend", "item": "iron-ore"}, game, CTX)
            solver.assert_called_once_with({"secret": 1})
        self.assertNotIn("secret", json.dumps(r))
        self.assertEqual(r["charging_kw"], 4000)
        self.assertEqual(
            calls[-1], ("robot_preview", {"action": "network", "id": 5, "layout": solver.return_value})
        )
        self.assertNotIn("propose", dict(calls))

    def test_robots_use_game_stock_and_honor_review(self):
        calls = []

        def game(name, args):
            calls.append((name, args))
            if name == "robot_survey":
                return {"id": 6}
            return {"approval": True}

        for cmd, args in [
            ("robots fleet 10 50", {"op": "fleet", "construction": 10, "logistic": 50}),
            (
                "robots request iron-plate 15 105 205",
                {"op": "request", "item": "iron-plate", "count": 15, "x": 105, "y": 205},
            ),
            ("организуй доставку боеприпасов на периметр и автоматический ремонт", {"op": "defend"}),
            ("оптимизируй сеть дронов", {"op": "optimize"}),
        ]:
            reply = agent.Agent(None).turn({"question": cmd}, WORLD, game)
            self.assertTrue("approve" in reply.lower() or "одобряю" in reply.lower())
            self.assertEqual(
                calls[-2:],
                [("robot_survey", args), ("propose", {"action": "network", "id": 6, "layout": []})],
            )
        calls.clear()
        agent.Agent(None).turn({"question": "Оптимизируй сеть дронов?"}, WORLD, game)
        self.assertEqual(calls, [])

    def test_reject_invalid_logistics_and_edits(self):
        def game(*_):
            self.fail("unvalidated call")

        for a in [
            {"op": "status"},
            {"op": "load", "logistic": True},
            {"op": "cover", "radius": 301},
            {"op": "extend", "item": "iron-ore", "x": 1, "y": 1},
            {"op": "defend", "layout": []},
            {"op": "request", "item": "iron", "x": 1, "y": 2},
        ]:
            with self.assertRaises(ValueError):
                agent.proposal("propose_network", a, game, CTX)
        for a in [
            {"op": "mark", "draft": 1, "x": 1, "y": 1},
            {"op": "help", "draft": 3},
            {"op": "build", "draft": False},
        ]:
            with self.assertRaises(ValueError):
                agent.proposal("propose_blueprint", a, game, CTX)
        for a in [
            {"slot": 7},
            {"draft": 1, "slot": 4},
            {"profile": "delete"},
            {"rotation": 1},
            {"edits": [{"id": 1, "tags": "x"}]},
            {"edits": [{"id": 1, "dx": 1.5}]},
            {"edits": [{"id": 1, "omit": True, "dx": 1}]},
            {"edits": [{"add": "box", "x": 1}]},
            {"edits": [{"id": 1, "direction": 0}] * 65},
        ]:
            with self.assertRaises(ValueError):
                agent.facts("blueprint_preview", a, game, CTX)
        with self.assertRaises(ValueError):
            agent.facts("blueprint_inspect", {}, game, {"blueprints": {}})
        with self.assertRaises(ValueError):
            agent.facts("robot_status", {}, game, {})

    def test_replan_around_rejected_footprints(self):
        calls = []

        def game(name, args):
            calls.append(name)
            if name == "robot_survey":
                return {"id": 5, "terrain": {"blocked": {}}}
            if len(calls) == 2:
                return {"error": "robot_retry", "blocked": [[1, 2, 3, 4]]}
            return {"started": True}

        with patch.object(robonet, "solve", return_value=[["roboport", 1, 2]]) as solver:
            r = agent.proposal("propose_network", {"op": "cover"}, game, CTX)
            self.assertTrue(r["started"])
            self.assertEqual(calls, ["robot_survey", "propose", "propose"])
            solver.assert_called_with({"blocked": [[1, 2, 3, 4]]})

    def test_congestion_advice_is_read_only(self):
        def game(name, args):
            if name == "audit":
                return {"recipes": {}}
            self.assertEqual((name, args), ("robot_survey", {"op": "status"}))
            return {"hot": {"x": 14, "y": 12, "waiting": 7, "streak": 3}}

        a = agent.Agent(None)
        tip = a.turn({"alert": "audit"}, WORLD, game)
        self.assertIn("robots optimize 14 12 24", tip)
        self.assertIsNone(a.turn({"alert": "audit"}, WORLD, game))

    def test_private_status(self):
        raw = {
            "ports": 4,
            "networks": 2,
            "waiting": 7,
            "hot": {"x": 2, "y": 10, "waiting": 7, "label": "secret"},
            "rows": [{"id": 2, "charging": 2, "secret": "address"}],
        }
        r = agent.facts("robot_status", {}, lambda *_: raw, CTX)
        self.assertNotIn("secret", json.dumps(r))
        self.assertEqual(r["hot"]["waiting"], 7)

    def test_compare_two_drafts_and_place_only_selected(self):
        calls = []
        plan = iter(
            [
                {"tool": "blueprint_inspect", "args": {}},
                {"tool": "blueprint_preview", "args": {"profile": "upgrade"}},
                {
                    "tool": "blueprint_preview",
                    "args": {
                        "draft": 2,
                        "edits": [
                            {"id": 1, "replace": "transport-belt", "dx": -1},
                            {"add": "inserter", "x": 1.5, "y": 1.5, "direction": 4},
                        ],
                    },
                },
                {"tool": "propose_blueprint", "args": {"op": "build", "draft": 3}},
                {"answer": "Собираю второй вариант."},
            ]
        )

        def model(_, data):
            self.assertNotIn("secret", json.dumps(data))
            return next(plan)

        def game(name, args):
            calls.append((name, args))
            if name == "propose":
                return {"started": True}
            return {
                "total": 1,
                "draft": len(calls),
                "encoded": "secret",
                "rows": [
                    {
                        "id": 1,
                        "x": 2.5,
                        "y": 0.5,
                        "name": "transport-belt",
                        "choices": ["fast-transport-belt"],
                        "tags": "secret",
                        "wires": "secret",
                    }
                ],
                "label": "secret",
                "saved": {"iron-plate": 1},
                "locked": [],
            }

        agent.Agent(model).turn(
            {"question": "Переделай схему с учётом моих ресурсов и собери лучший вариант."}, WORLD, game
        )
        self.assertEqual(
            [a for name, a in calls if name == "propose"],
            [{"action": "blueprint", "op": "build", "draft": 3}],
        )
        self.assertEqual(len(calls), 4)

    def test_shortcuts_leave_design_unplaced(self):
        calls = []

        def game(name, args):
            calls.append((name, args))
            if name == "propose":
                return {"started": True, "marked": 1}
            return {"draft": 8, "changed": 1, "x": 1, "y": 3, "need": {"inserter": 3}}

        a = agent.Agent(None)
        self.assertIn("8", a.turn({"question": "Улучши чертёж"}, WORLD, game))
        self.assertEqual(calls, [("blueprint_preview", {"profile": "upgrade"})])
        a.turn({"question": "blueprint mark draft 8"}, WORLD, game)
        self.assertEqual(calls[-1], ("propose", {"action": "blueprint", "op": "mark", "draft": 8}))
