"""Goal continuation and isolation from old context, alerts and ordinary jobs."""

import copy
import unittest
from unittest.mock import Mock

import agent
import goal_tools

START = {
    "op": "start",
    "title": "Укрепить север",
    "steps": ["Произвести стены", "Поставить стены", "Подвести питание"],
}
GOAL = {
    "id": 12,
    "version": 3,
    "step": 1,
    "title": START["title"],
    "steps": START["steps"],
    "status": "active",
    "running": False,
    "here": True,
    "surface": 1,
    "reports": ["Made 5 walls."],
    "current_limit": "5 walls",
    "updates": ["Task 9. Stop at 5 walls."],
    "internal": "no",
}
CONTEXT = {
    "goals": True,
    "teammate": {"autonomous": True, "multitask": True},
    "world_view": True,
    "surface": "nauvis",
}


class GoalTests(unittest.TestCase):
    def drive(self, raw, commands, game, **event):
        decisions = iter([*({"tool": name, "args": args} for name, args in commands), {"answer": "ok"}])
        seen = []

        def ask(prompt, data):
            seen.append(copy.deepcopy(data))
            return next(decisions)

        text = agent.Agent(ask).turn({"question": "Цель — укрепить север", "revision": 0, **event}, raw, game)
        self.assertEqual(text, "ok")
        return seen

    def test_create_and_submit_one_real_order(self):
        game = Mock(side_effect=[{"goal": GOAL}, {"started": True}])
        action = {"action": "craft", "item": "stone-wall", "count": 5}
        steps = self.drive(
            CONTEXT, [("goal_plan", START), ("propose_work", action), ("goal_plan", START)], game
        )
        self.assertEqual([c.args[0] for c in game.call_args_list], ["goal_plan", "propose"])
        self.assertEqual(game.call_args_list[0].args[1], START)
        self.assertEqual(steps[1]["factory"]["goal"]["title"], START["title"])
        self.assertIn("error", steps[-1]["results"][-1]["result"])
        self.assertNotIn("internal", steps[-1]["factory"]["goal"])

    def test_automatic_check_uses_saved_goal_and_current_revision(self):
        move = {"op": "advance", "evidence": "Пять стен в инвентаре"}
        game = Mock(return_value={"goal": {**GOAL, "step": 2, "version": 4, "completed": [move["evidence"]]}})
        seen = self.drive(
            {**CONTEXT, "goal": GOAL},
            [("goal_plan", START), ("propose_engineer", {"action": "stop"}), ("goal_plan", move)],
            game,
            goal_turn=True,
        )
        self.assertTrue(seen[0]["goal_continuation"])
        self.assertEqual(seen[0]["factory"]["goal"]["updates"], GOAL["updates"])
        self.assertEqual(seen[0]["factory"]["goal"]["current_limit"], "5 walls")
        game.assert_called_once_with("goal_plan", {**move, "id": 12, "version": 3})
        self.assertEqual(seen[-1]["factory"]["goal"]["step"], 2)

    def test_invalid_or_inactive_goal_never_continues(self):
        for raw in (
            {},
            GOAL | {"running": True},
            GOAL | {"status": "paused"},
            GOAL | {"here": False},
            GOAL | {"status": "review"},
            GOAL | {"step": 20},
        ):
            game, model = Mock(), Mock()
            agent.Agent(model).turn({"goal_turn": True, "question": "Check"}, {**CONTEXT, "goal": raw}, game)
            game.assert_not_called()
            model.assert_not_called()

    def test_plain_fields_and_revision_are_owned_by_game(self):
        game = Mock()
        bad: dict
        for bad in (
            START | {"steps": []},
            START | {"title": "[item=car]"},
            START | {"steps": ["one"] * 25},
            START | {"version": 42},
            START | {"steps": ["Я" * 241]},
            START | {"approve": True},
        ):
            with self.assertRaises(ValueError):
                goal_tools.edit(bad, game, CONTEXT, False)
        game.assert_not_called()
        raw = {**CONTEXT, "goal": GOAL}
        game.return_value = {"error": "goal_busy"}
        res = goal_tools.edit({"op": "advance", "evidence": "checked"}, game, raw, True)
        self.assertIn("outstanding", res["error"])
        self.assertEqual(raw["goal"], GOAL)
        self.assertNotIn("goal", agent.context({"goal": GOAL}))
