"""No connection to a game or external service."""

import unittest
from unittest.mock import Mock, call

import agent
import commander

ROUTE = {
    "walking": True,
    "x": 1.5,
    "y": 2,
    "goal_x": 18,
    "goal_y": 3,
    "id": 58,
    "detours": 1,
    "options": [
        {"choice": 1, "x": 1, "y": -3, "steps": 10, "label": "ignore this"},
        {"choice": 2, "x": 2, "y": 6, "steps": 9},
    ],
    "device": "excluded",
}


class Routes(unittest.TestCase):
    def test_only_disclosed_exits_and_no_arbitrary_destinations(self):
        choose = {"tool": "route_via", "args": {"choice": 2, "id": 58}}
        model = Mock(
            side_effect=[
                choose,
                {"tool": "route_status", "args": {}},
                {"tool": "route_via", "args": {"id": 58, "x": 34, "y": 55}},
                {"tool": "route_via", "args": {"id": 58, "choice": True}},
                {"tool": "route_via", "args": {"id": 57, "choice": 2}},
                choose,
                choose,
                {"answer": "Иду в обход."},
            ]
        )
        model.window = 128000
        game = Mock(side_effect=[ROUTE, {"rerouted": True, "x": 2, "y": 6}])
        reply = agent.Agent(model).turn(
            {"question": "Обойди с юга"}, {"world_view": True, "route": ROUTE}, game
        )
        self.assertEqual(reply, "Иду в обход.")
        self.assertEqual(game.call_args_list, [call("route_status", {}), call("route_via", choose["args"])])
        self.assertNotIn("ignore this", str(model.call_args))
        self.assertNotIn("excluded", str(model.call_args))

    def test_detour_does_not_use_chat_or_allow_game_operations(self):
        model = Mock(return_value={"choice": 2, "id": 95, "tool": "propose"})
        client = Mock()
        commander.handle_turn(
            client, agent.Agent(model), {"alert": "detour", "route": ROUTE}, {"history": "private text"}
        )
        self.assertEqual(client.call.call_args_list, [call("route_choice", {"id": 58, "choice": 2})])
        self.assertEqual(model.call_count, 1)
        fields = model.call_args.args[1]
        self.assertNotIn("id", fields)
        self.assertNotIn("excluded", str(fields))
        self.assertNotIn("private text", str(fields))
        self.assertNotIn("ignore this", str(fields))

    def test_bad_reply_or_offline_uses_first_exit_without_replacing_work(self):
        for model in (
            None,
            Mock(side_effect=OSError()),
            Mock(return_value={"choice": 99}),
            Mock(return_value={"tool": "stop"}),
        ):
            client = Mock()
            commander.handle_turn(client, agent.Agent(model), {"alert": "detour", "route": ROUTE}, {})
            client.call.assert_called_once_with("route_choice", {"id": 58, "choice": 1})

    def test_no_model_call_or_move_without_valid_choices(self):
        client, model = Mock(), Mock()
        commander.handle_turn(client, agent.Agent(model), {"alert": "detour", "route": {"options": []}}, {})
        model.assert_not_called()
        client.call.assert_not_called()
