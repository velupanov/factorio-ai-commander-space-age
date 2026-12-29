"""Synthetic game and provider fixtures only."""

import io
import json
import unittest
from unittest.mock import Mock, patch

import agent
import commander
import edit_tools
import provider

CTX = {
    "task_changes": True,
    "recipe_tools": True,
    "world_view": True,
    "activity_details": True,
    "blueprints": {"editable": True, "circuits": True, "ghosts": {"total": 0}},
}
EDIT = {"id": 7, "item": "laser-turret", "version": 2, "count": 5}


class EditTests(unittest.TestCase):
    def test_existing_job_can_be_steered_after_order_was_sent(self):
        decisions = iter(
            [
                {"tool": "task_targets", "args": {}},
                {"tool": "revise_task", "args": EDIT},
                {"tool": "propose_build", "args": {"entities": [{"name": "laser-turret", "x": 0, "y": 0}]}},
                {"answer": "Ещё три"},
            ]
        )
        seen = []

        def ask(_, data):
            seen.append(json.loads(json.dumps(data)))
            return next(decisions)

        game = Mock(
            side_effect=[
                {"rows": [{**EDIT, "count": 10, "built": 2, "extra": "private"}]},
                {**EDIT, "updated": True, "remaining": 3, "private": "private"},
            ]
        )
        event = {
            "question": "Поставь 10 турелей",
            "revision": 1,
            "steering": ["Пусть их будет пять"],
            "submitted": True,
        }
        self.assertEqual(agent.Agent(ask).turn(event, CTX, game), "Ещё три")
        self.assertEqual(game.call_count, 2)
        game.assert_called_with("revise_task", EDIT)
        results = seen[-1]["results"]
        self.assertEqual(results[1]["result"]["remaining"], 3)
        self.assertIn("error", results[-1]["result"])
        self.assertNotIn("private", json.dumps(seen))

    def test_ids_cannot_be_guessed_or_replayed_without_a_read(self):
        game = Mock()
        self.assertIn("error", edit_tools.revise(EDIT, game, CTX, set()))
        for args in (
            {**EDIT, "id": True},
            {**EDIT, "version": -1},
            {**EDIT, "count": 0},
            {**EDIT, "approve": True},
        ):
            with self.assertRaises(ValueError):
                edit_tools.revise(args, game, CTX, {(7, 2, "laser-turret")})
        with self.assertRaises(ValueError):
            agent.facts("task_targets", {}, game, {})
        with self.assertRaises(ValueError):
            agent.facts("recipe_catalog", {"eval": "raw"}, game, CTX)
        game.assert_not_called()

    def test_catalog_and_bound_ghost(self):
        raw = {
            "rows": [
                {
                    "name": "sulfur",
                    "machines": ["chemical-plant"],
                    "ingredients": [
                        {"type": "fluid", "name": "water", "amount": 30, "description": "private"}
                    ],
                    "products": [{"type": "item", "name": "sulfur", "amount": 2}],
                    "enabled": True,
                    "raw": "private",
                }
            ]
        }
        game = Mock(return_value=raw)
        result = agent.facts("recipe_catalog", {"product": "sulfur"}, game, CTX)
        self.assertNotIn("private", json.dumps(result))
        self.assertEqual(result["rows"][0]["ingredients"][0]["type"], "fluid")
        row = {
            "name": "chemical-plant",
            "type": "entity-ghost",
            "id": 200,
            "x": 611.5,
            "y": -912.5,
            "recipe": "sulfur",
            "item": "chemical-plant",
        }
        game.return_value = {"rows": [row]}
        self.assertEqual(agent.facts("ghost_search", {"recipe": "sulfur"}, game, CTX)["rows"][0]["id"], 200)
        self.assertEqual(agent.facts("map_search", {}, game, CTX)["rows"][0]["id"], 200)
        change = {"id": 200, "x": 611.5, "y": -912.5, "ghost": True, "recipe": "plastic-bar"}
        agent.proposal("propose_recipe", change, game, CTX)
        game.assert_called_with("propose", {"action": "set_recipe", **change})
        for malformed in ({**change, "ghost": 1}, {**change, "approved": True}, {**change, "id": None}):
            with self.assertRaises(ValueError):
                agent.proposal("propose_recipe", malformed, game, CTX)

    def test_new_ghost_layout_uses_only_validated_draft(self):
        request = {
            "entities": [
                {"name": "chemical-plant", "x": 0.5, "y": 0.5, "recipe": "sulfur", "quality": "uncommon"}
            ],
            "x": 800,
            "y": 15,
        }
        game = Mock(
            side_effect=[
                {"draft": 44, "site_required": True},
                {"error": "recipe_machine"},
                {"draft": 16},
                {"marked": 1},
            ]
        )
        for err in ("draft_site", "recipe_machine"):
            self.assertEqual(agent.proposal("propose_ghosts", request, game, CTX)["error"], err)
        self.assertEqual(agent.proposal("propose_ghosts", request, game, CTX), {"marked": 1})
        self.assertEqual(game.call_count, 4)
        self.assertEqual(game.call_args_list[0].args[1]["edits"][0]["quality"], "uncommon")
        game.assert_called_with("propose", {"action": "blueprint", "op": "mark", "draft": 16})
        self.assertNotIn("Research", agent.plan_facts({"error": "unexpected"})["error"])


def stream():
    events = [
        {"type": "response.output_item.added", "item": {"type": "reasoning", "encrypted_content": "private"}},
        {"type": "response.reasoning_text.delta", "delta": "private"},
        {"type": "response.reasoning_summary_text.delta", "delta": "Проверка "},
        {"type": "response.reasoning_summary_text.delta", "delta": "турелей"},
        {"type": "response.reasoning_summary_text.done", "text": "Проверка турелей"},
        {"type": "response.output_text.delta", "delta": '{"answer":"ok"}'},
        {
            "type": "response.completed",
            "response": {
                "metadata": {"ip": "private"},
                "output": [
                    {
                        "type": "reasoning",
                        "summary": [
                            {"type": "summary_text", "text": "Проверка турелей"},
                            {"type": "reasoning_text", "text": "private"},
                        ],
                    }
                ],
            },
        },
    ]
    return io.BytesIO(b"".join(b"data: " + json.dumps(e).encode() + b"\n" for e in events))


class DetailsTests(unittest.TestCase):
    def test_stream_and_fallback(self):
        tunnel = Mock()
        tunnel.call.return_value = {"active": True}
        with (
            patch.object(
                provider, "fetch", return_value={"models": [{"slug": provider.ASTRA, "visibility": "list"}]}
            ),
            patch.object(provider, "plan_token", return_value="fixture"),
            patch.object(provider, "request") as post,
        ):
            model = provider.Model("plan")
            progress = commander.TurnProgress(
                tunnel, {"turn_id": 1, "revision": 0, "activity_details": True}, model
            )
            post.return_value.__enter__.return_value = stream()
            self.assertEqual(progress("test", {"question": "test"}), {"answer": "ok"})
            self.assertEqual(post.call_args.kwargs["body"]["reasoning"]["summary"], "auto")
            updates = [v.args[1] for v in tunnel.call.call_args_list]
            self.assertIn("Проверка турелей", [r.get("summary") for r in updates])
            self.assertNotIn("private", json.dumps(updates))
            self.assertEqual(progress.tier, "normal")
            post.side_effect = [provider.SummaryRejected(), stream()]
            self.assertEqual(progress("test", {"question": "test"}), {"answer": "ok"})
            self.assertNotIn("summary", post.call_args.kwargs["body"]["reasoning"])
            self.assertFalse(model.allow_summary)
            self.assertFalse(progress.summary)

    def test_previews_are_transient_bounded_and_do_not_leak_context(self):
        tunnel = Mock()
        tunnel.call.return_value = {"active": True}
        p = commander.TurnProgress(tunnel, {"turn_id": 1, "activity_details": True}, None)
        for i in range(10):
            args = {"token": "private", "value": "Ж" * 150 + "private"}
            p.tool_status("map_search", args)
            p.tool_status("map_search", args, {"row": i, "content": "*" * 150 + "private"})
        self.assertEqual(len(p.tools), 6)
        self.assertTrue(
            all(
                len(item[key]) <= 120 and item[key].endswith("…")
                for item in p.tools
                for key in ("input", "output")
            )
        )
        self.assertNotIn("private", json.dumps([r.args[1] for r in tunnel.call.call_args_list]))
        self.assertNotIn("output", tunnel.call.call_args_list[0].args[1]["tools"][0])

    def test_progress_wraps_model_tools(self):
        class Model:
            fast_supported = False

            def __init__(self):
                self.replies = iter([{"tool": "task_targets", "args": {}}, {"answer": "Done"}])

            def __call__(self, prompt, data, **kwargs):
                return next(self.replies)

        game = Mock()
        game.call.side_effect = lambda name, args: (
            {"active": True} if name == "answer_status" else {"total": 0, "rows": []}
        )
        commander.handle_turn(game, agent.Agent(Model()), {"question": "Что в очереди?", "turn_id": 1}, CTX)
        updates = [v.args[1] for v in game.call.call_args_list if v.args[0] == "answer_status"]
        self.assertTrue(any("tools" in r and "output" in r["tools"][-1] for r in updates))
        self.assertEqual(game.call.call_args.args[0], "reply")
        self.assertNotIn("tools", game.call.call_args.args[1])
