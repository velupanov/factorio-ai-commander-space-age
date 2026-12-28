"""Synthetic model turns and transport checks. No account or real save needed."""

import json
import unittest
from unittest.mock import Mock, call

import agent
import commander

WORLD = {
    "surface": "nauvis",
    "x": 0,
    "y": 0,
    "world_view": True,
    "blueprints": {"editable": True, "circuits": True, "slots": []},
    "teammate": {"selective_approval": True},
}
CTX = agent.context(WORLD)
LOGIC = {
    "kind": "arithmetic",
    "op": "*",
    "left": "signal-X",
    "left_net": "red",
    "right": 3,
    "out": "signal-Y",
}
EDGE = {"from": 101, "to": 102, "source": "out", "target": "in", "color": "green"}


class CircuitTests(unittest.TestCase):
    def test_paged_design_and_privacy(self):
        raw = {
            "total": 3001,
            "matched": 1200,
            "next_offset": 1088,
            "wire_count": 4040,
            "next_wire_offset": 2176,
            "wires": [{**EDGE, "extra": "private"}],
            "rows": [
                {
                    "id": 1900001,
                    "name": "arithmetic-combinator",
                    "label": "private",
                    "logic": {**LOGIC, "script": "private"},
                    "control_behavior": "private",
                    "tags": "private",
                }
            ],
            "encoded": "private",
        }
        game = Mock(return_value=raw)
        args = {"draft": 5, "offset": 1024, "circuit_only": True, "wire_offset": 2080}
        result = agent.facts("blueprint_inspect", args, game, CTX)
        self.assertNotIn("private", json.dumps(result))
        self.assertEqual(result["rows"][0]["id"], 1900001)
        self.assertEqual(result["rows"][0]["logic"], LOGIC)
        self.assertEqual(result["wires"], [EDGE])
        self.assertEqual(result["next_offset"], 1088)
        self.assertEqual(result["next_wire_offset"], 2176)
        self.assertEqual(game.call_args, call("blueprint_inspect", args))

    def test_live_circuit(self):
        args = {"edits": [{"id": 101, "logic": LOGIC}], "wires": [{**EDGE, "remove": True}]}
        ports = [
            {
                "network": 32,
                "color": "green",
                "side": "out",
                "signals": [{"signal": "signal-X", "count": -5, "extra": "private"}],
            }
        ]
        game = Mock(
            side_effect=[
                {
                    "rows": [{"id": 101, "name": "arithmetic-combinator", "ports": ports, "logic": LOGIC}],
                    "wires": [EDGE],
                },
                {"settings": 1, "wires": 1, "requires_review": True},
                {"approval": True, "review_reasons": ["circuit"]},
            ]
        )
        scan = agent.facts("circuit_scan", {"x": 4, "y": 9, "connected": True}, game, CTX)
        self.assertEqual(scan["rows"][0]["ports"][0]["signals"][0]["count"], -5)
        self.assertNotIn("private", json.dumps(scan))
        preview = agent.facts("preview_circuit", args, game, CTX)
        self.assertTrue(preview["requires_review"])
        self.assertFalse(preview["awaiting_local_approval"])
        proposal = agent.plan_facts(agent.proposal("propose_circuit", args, game, CTX), True)
        self.assertTrue(proposal["awaiting_local_approval"])
        self.assertFalse(proposal["started"])
        self.assertEqual(proposal["review_reasons"], ["circuit"])
        self.assertEqual(game.call_args, call("propose", {"action": "circuit", **args}))

    def test_direct_turrets_no_blueprint(self):
        entities = [
            {"name": "laser-turret", "x": 0, "y": 0},
            {"name": "flamethrower-turret", "x": 3, "y": 0.5},
        ]
        steps = iter(
            [
                {"tool": "blueprint_parts", "args": {"query": "turret"}},
                {"tool": "propose_build", "args": {"entities": entities, "x": 20, "y": 40}},
                {"answer": "Строю."},
            ]
        )
        game = Mock(
            side_effect=[
                {"rows": [{**e, "direct": True} for e in entities]},
                {"started": True, "targets": 2, "direct": True},
            ]
        )
        agent.Agent(lambda *_: next(steps)).turn(
            {"question": "Поставь обе турели сам без чертежа."}, WORLD, game
        )
        self.assertEqual(
            game.call_args_list,
            [
                call("blueprint_parts", {"query": "turret"}),
                call(
                    "propose",
                    {
                        "action": "blueprint",
                        "op": "direct",
                        "edits": [{"add": e["name"], "x": e["x"], "y": e["y"]} for e in entities],
                        "x": 20,
                        "y": 40,
                    },
                ),
            ],
        )

    def test_new_and_iterated(self):
        game = Mock(return_value={"draft": 17, "custom": True, "rows": []})
        plan = {
            "blank": True,
            "edits": [
                {
                    "add": "constant-combinator",
                    "x": 0.5,
                    "y": 0.5,
                    "key": "src",
                    "logic": {"kind": "constant", "signals": [{"signal": "signal-X", "count": 4}]},
                },
                {
                    "add": "arithmetic-combinator",
                    "x": 2,
                    "y": 0.5,
                    "direction": 4,
                    "key": "a",
                    "logic": LOGIC,
                },
            ],
            "wires": [{"from": "src", "to": "a", "color": "red"}],
        }
        self.assertTrue(agent.facts("blueprint_preview", plan, game, CTX)["custom"])
        for logic in [
            {
                "kind": "decider",
                "conditions": [
                    {"left": "signal-X", "op": ">", "right": 0},
                    {"join": "and", "left": "iron-plate@rare", "op": "!=", "right": 98},
                ],
                "outputs": [{"signal": "signal-Y", "count": 1}],
                "otherwise": [{"signal": "signal-X", "copy": True}],
            },
            {"kind": "selector", "op": "select", "index": "signal-A", "max": False},
            {"kind": "gate", "read": "hold"},
        ]:
            agent.facts(
                "blueprint_preview",
                {
                    "draft": 17,
                    "edits": [{"id": 1, "logic": logic}, {"add": "wooden-chest", "x": 305.5, "y": 0.5}],
                },
                game,
                CTX,
            )
        for op in ("direct", "save"):
            agent.proposal("propose_blueprint", {"op": op, "draft": 17}, game, CTX)
            self.assertEqual(game.call_args, call("propose", {"action": "blueprint", "op": op, "draft": 17}))

    def test_no_raw_or_unsupported_commands(self):
        game = Mock()
        old = {"blueprints": {"editable": True, "slots": []}}
        for name, args, ctx in [
            ("propose_circuit", {"wires": [EDGE]}, old),
            ("propose_circuit", {"edits": [{"id": False, "logic": LOGIC}]}, CTX),
            ("propose_circuit", {"wires": [{**EDGE, "color": "copper"}]}, CTX),
            ("propose_circuit", {"wires": [{**EDGE, "from": "x"}]}, CTX),
            ("propose_circuit", {"wires": [{**EDGE, "approve": True}]}, CTX),
            ("propose_circuit", {"edits": [{"id": 1, "logic": {**LOGIC, "right": 2**32}}]}, CTX),
            ("propose_circuit", {"edits": [{"id": 1, "logic": {**LOGIC, "out": "secret\\n!"}}]}, CTX),
            ("propose_build", {"entities": [{"name": "inserter", "x": 0.5, "y": 0.5, "tags": {}}]}, CTX),
            ("propose_build", {"entities": []}, CTX),
            ("propose_blueprint", {"op": "direct", "draft": 1}, old),
            ("propose_blueprint", {"op": "save", "draft": 1, "overwrite": True}, CTX),
            ("blueprint_preview", {"blank": True, "draft": 1}, CTX),
            ("blueprint_preview", {"edits": [{"id": 1, "logic": LOGIC}]}, old),
            ("blueprint_preview", {"edits": [{"id": 1, "control_behavior": {}}]}, CTX),
            ("circuit_scan", {"radius": 65}, CTX),
            ("circuit_scan", {"x": 2}, CTX),
            ("circuit_scan", {"surface": "other"}, CTX),
            ("blueprint_parts", {"query": "x*"}, CTX),
        ]:
            with self.subTest(name=name, args=args), self.assertRaises((ValueError, TypeError)):
                (agent.proposal if name.startswith("propose") else agent.facts)(name, args, game, ctx)
        game.assert_not_called()

    def test_automatic_repetition(self):
        plan = {
            "entities": [
                {"name": "constant-combinator", "x": 0.5, "y": 0.5, "key": "a"},
                {"name": "small-lamp", "x": 1.5, "y": 0.5, "key": "b"},
            ],
            "wires": [{"from": "a", "to": "b", "color": "red"}],
            "array": {"rows": 16, "columns": 32, "dx": 2, "dy": 1},
        }
        game = Mock(return_value={"started": True, "direct": True, "targets": 1024})
        agent.proposal("propose_build", plan, game, CTX)
        spec = game.call_args.args[1]
        self.assertEqual(len(spec["edits"]), 1024)
        self.assertEqual(spec["edits"][-1], {"add": "small-lamp", "x": 63.5, "y": 15.5})
        self.assertEqual(spec["wires"][-1], {"from": 1023, "to": 1024, "color": "red"})
        for grid in [
            {"rows": 0, "columns": 1, "dx": 1, "dy": 1},
            {"rows": 2**31 - 1, "columns": 2, "dx": 1, "dy": 1},
        ]:
            with self.assertRaises(ValueError):
                agent.proposal("propose_build", {**plan, "array": grid}, game, CTX)
        self.assertEqual(game.call_count, 1)

    def test_selectors(self):
        for row in [
            {"op": "select", "index": "signal-A", "compare": ">="},
            {"op": "time", "day": "signal-Y", "length": "signal-Z"},
            {"op": "quality-filter", "quality": "rare", "compare": ">="},
            {"op": "quality-transfer", "quality": "rare", "out": "iron-plate"},
            {"op": "quality-transfer", "left": "copper-plate", "out": "iron-plate"},
        ]:
            logic = {"kind": "selector", **row}
            game = Mock(return_value={"rows": [{"id": 101, "name": "selector-combinator", "logic": logic}]})
            response = agent.facts(
                "blueprint_preview", {"draft": 1, "edits": [{"id": 101, "logic": logic}]}, game, CTX
            )
            self.assertEqual(response["rows"][0]["logic"], logic)

    def test_exact_placement_without_model(self):
        game = Mock(
            side_effect=[
                {"rows": [{"name": "flamethrower-turret", "width": 2, "height": 3, "direct": True}]},
                {"started": True, "direct": True},
            ]
        )
        reply = agent.Agent(None).turn({"question": "place flamethrower-turret -10 12.5"}, WORLD, game)
        self.assertIn("without ghosts", reply)
        self.assertEqual(
            game.call_args,
            call(
                "propose",
                {
                    "action": "blueprint",
                    "op": "direct",
                    "edits": [{"add": "flamethrower-turret", "x": 0.0, "y": 0.5, "direction": 0}],
                    "x": -10,
                    "y": 12,
                },
            ),
        )

    def test_large_layout_transport(self):
        args = {
            "action": "solar",
            "entities": [{"n": "solar-panel", "x": i, "y": 10, "d": 0} for i in range(4000)],
        }
        stream = Mock()
        stream.readline.return_value = b'{"ok":true,"data":{"received":1}}\n'
        tunnel = commander.Tunnel(stream)
        tunnel.call("propose", args)
        payload = [c.args[0] for c in stream.write.call_args_list]
        self.assertTrue(all(len(p) < 48002 for p in payload))
        self.assertGreater(len(payload), 1)
        packets = [json.loads(line) for line in payload]
        self.assertTrue(all(p["cmd"] == "layout_part" and p["args"]["kind"] == "propose" for p in packets))
        self.assertEqual([p["args"]["index"] for p in packets], list(range(1, len(packets) + 1)))
        self.assertEqual([p["args"]["final"] for p in packets], [False] * (len(packets) - 1) + [True])
        self.assertEqual(json.loads("".join(p["args"]["message"] for p in packets)), args)
        with self.assertRaises(ValueError):
            tunnel.call("propose", dict(args, action="stop"))
