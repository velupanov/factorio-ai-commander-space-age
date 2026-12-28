"""Private companion tools, simulated chat and authorization boundaries."""

import unittest
from unittest.mock import Mock, call

import agent

WORLD: dict = {
    "surface": "nauvis",
    "surface_index": 1,
    "world_view": True,
    "teammate": dict.fromkeys(
        (
            "autonomous",
            "multitask",
            "rendezvous",
            "delivery",
            "shared_crafting",
            "beacon_modules",
            "portable",
            "infrastructure",
            "selective_approval",
        ),
        True,
    ),
    "blueprints": {
        "queued": 0,
        "ghosts": {
            "total": 2,
            "tracked": 0,
            "need": {"iron-chest": 2},
            "rows": [{"name": "iron-chest", "x": 1320, "y": 599, "tags": {"private": 1}}],
        },
    },
}


class Orders(unittest.TestCase):
    def test_defense_question_is_read_only(self):
        game = Mock(
            return_value={
                "side": "east",
                "spitters": 7,
                "nests": 1,
                "empty": 3,
                "private": "not for the model",
            }
        )
        advice = agent.Agent().turn({"question": "У меня проблема с плеваками, что делать?"}, WORLD, game)
        self.assertIn("defense mark east", advice)
        self.assertIn("7", advice)
        self.assertNotIn("private", advice)
        game.assert_called_once_with("defense_scan", {})

    def test_ghosts_are_independent_of_projects(self):
        ctx = agent.context(WORLD)
        self.assertNotIn("private", str(ctx))
        self.assertEqual(ctx["blueprints"]["ghosts"]["total"], 2)
        game = Mock(return_value=WORLD["blueprints"]["ghosts"])
        reply = agent.local_command("Видишь призраков?", game, ctx)
        self.assertIn("1320", reply)
        game.assert_called_once_with("ghost_search", {})
        game.return_value = {"targets": 2, "queued": 1, "started": True}
        agent.local_command("Дострой все призраки", game, ctx)
        self.assertEqual(game.call_args, call("propose", {"action": "blueprint", "op": "help_all"}))

    def test_actions_and_coordinates(self):
        for text, order in [
            ("Укрепи мою базу", {"action": "fortify", "op": "build"}),
            ("defense mark north", {"action": "fortify", "op": "mark", "side": "north"}),
            ("defense blueprint west", {"action": "fortify", "op": "blueprint", "side": "west"}),
            ("Иди ко мне!", {"action": "come"}),
            ("workshop", {"action": "kit"}),
            ("отдай мне iron-plate 5", {"action": "hand", "item": "iron-plate", "count": 5}),
            ("bring transport-belt 8", {"action": "bring", "item": "transport-belt", "count": 8}),
            ("rail -71 13 109 13", {"action": "rail", "x": -71, "y": 13, "end_x": 109, "end_y": 13}),
            ("freight copper-ore", {"action": "freight", "item": "copper-ore"}),
            (
                "freight iron-ore 600 400 -28 30",
                {"action": "freight", "item": "iron-ore", "x": 600, "y": 400, "base_x": -28, "base_y": 30},
            ),
            (
                "schedule 0 1 11 22 33 44",
                {
                    "action": "schedule",
                    "x": 0,
                    "y": 1,
                    "load_x": 11,
                    "load_y": 22,
                    "unload_x": 33,
                    "unload_y": 44,
                },
            ),
        ]:
            with self.subTest(question=text):
                game = Mock(return_value={"started": True})
                self.assertTrue(agent.local_command(text, game, agent.context(WORLD)))
                game.assert_called_once_with("propose", order)

    def test_repair_pack_queue(self):
        item = {"action": "craft", "count": 100, "item": "repair-pack", "remaining": 83, "stage": "waiting"}
        current = {**WORLD, "teammate": {**WORLD["teammate"], "tasks": [item]}}
        self.assertEqual(agent.context(current)["teammate"]["tasks"], [item])
        batch = {
            "started": True,
            "portion": {"item": "repair-pack", "count": 17, "remaining": 83, "hidden": "private"},
        }
        ctx = agent.context(WORLD)
        self.assertEqual(agent.plan_facts(batch, True)["portion"], {"count": 17, "remaining": 83})
        game = Mock(return_value=batch)
        for text in ("Скрафти мне 100 ремкомплектов!", "craft repair-pack 100"):
            game.reset_mock()
            reply = agent.local_command(text, game, ctx)
            game.assert_called_once_with("propose", {"action": "craft", "item": "repair-pack", "count": 100})
            self.assertIn("17", reply)
            self.assertIn("83", reply)
        game.reset_mock()
        self.assertIsNone(agent.local_command("Сделай 100 ремкомплектов?", game, ctx))
        self.assertIn("500", agent.local_command("Сделай 501 ремкомплект", game, ctx))
        game.assert_not_called()
        game.return_value = {"started": True, "locked": "repair-pack"}
        self.assertIn("откроется", agent.local_command("Сделай 100 ремкомплектов", game, ctx))
        self.assertIn("research", agent.local_command("craft repair-pack 100", game, ctx))

    def test_delivery_vs_beacon(self):
        game = Mock(return_value={"approval": True})
        ctx = agent.context(WORLD)
        agent.local_command("beacon speed-module-2 12", game, ctx)
        game.assert_called_once_with("propose", {"action": "beacon", "item": "speed-module-2", "count": 12})
        agent.local_command("bring speed-module-2 12", game, ctx)
        game.assert_called_with("propose", {"action": "bring", "item": "speed-module-2", "count": 12})
        for row in ({"x": 5}, {"count": 0}, {"count": True}, {"approve": True}):
            with self.assertRaises(ValueError):
                agent.proposal(
                    "propose_beacon", {"item": "speed-module-2", "count": 2, **row}, self.fail, ctx
                )

    def test_bad_arguments_and_old_relays(self):
        for name, args in [
            ("propose_rail", {"x": 1, "y": 0}),
            (
                "propose_schedule",
                {"x": 0, "y": 1, "load_x": 3, "load_y": 4, "unload_x": 0, "unload_y": 2, "approve": True},
            ),
            ("propose_freight", {"item": "iron-ore", "x": True, "y": 0}),
            ("propose_freight", {"item": "crude-oil"}),
            ("propose_defense", {"op": "mark", "side": "south", "entities": []}),
            ("propose_defense", {"op": "build", "ammo": "atomic-bomb"}),
            ("propose_blueprint", {"op": "help_all", "slot": 4}),
        ]:
            with self.subTest(name=name), self.assertRaises((ValueError, TypeError)):
                agent.proposal(name, args, self.fail, agent.context(WORLD))
        for name, args in [
            ("propose_engineer", {"action": "come"}),
            ("propose_work", {"action": "hand", "item": "rail", "count": 3}),
            ("propose_freight", {"item": "coal"}),
        ]:
            with self.assertRaises(ValueError):
                agent.proposal(name, args, self.fail, {"surface": "nauvis", "teammate": {}})

    def test_rail_data_stays_local(self):
        game = Mock(
            return_value={
                "total": 1,
                "rows": [{"name": "train-stop", "x": 15, "y": 3, "unique": True, "backer_name": "private"}],
            }
        )
        self.assertNotIn("private", str(agent.facts("rail_overview", {}, game, agent.context(WORLD))))
        game.return_value = {"need": {"rail": 100}, "end_x": 600, "end_y": 192, "started": True}
        planned = agent.facts("preview_freight", {"item": "stone"}, game, agent.context(WORLD))
        self.assertFalse(planned["started"])
        self.assertEqual(planned["need"], {"rail": 100})
        game.assert_called_with("preview_freight", {"item": "stone", "action": "freight"})

    def test_order_is_not_replayed(self):
        model = Mock(
            side_effect=[
                {"tool": "propose_freight", "args": {"item": "coal"}},
                {"tool": "propose_defense", "args": {"op": "mark"}},
                {"answer": "Поезд"},
            ]
        )
        model.window = 872000
        game = Mock(return_value={"started": True})
        self.assertEqual(
            agent.Agent(model).turn({"question": "Организуй доставку угля по рельсам."}, WORLD, game), "Поезд"
        )
        game.assert_called_once_with("propose", {"action": "freight", "item": "coal"})
