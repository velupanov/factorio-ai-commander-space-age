"""Local fixtures only. No account, external network requests or real saves."""

import io
import json
import unittest
from contextlib import contextmanager
from unittest.mock import patch

import agent
import commander
import conversation
import provider


class LongChatTests(unittest.TestCase):
    def test_long_turns_use_distinct_roles(self):
        requests = []
        text = "Мой план⚙ " * 1200
        answer = "Phased work. " * 400

        def model(prompt, data):
            requests.append(conversation.messages(data))
            return {"answer": answer + "ok"}

        bot = agent.Agent(model)
        for i in range(10):
            bot.turn({"question": text + str(i)}, {}, self.fail)
        last = requests[-1]
        self.assertEqual(len(last), 19)
        self.assertEqual([m["role"] for m in last], ["user", "assistant"] * 9 + ["user"])
        self.assertEqual(json.loads(last[0]["content"])["question"], text + "0")
        self.assertEqual(json.loads(last[1]["content"])["answer"], answer + "ok")
        self.assertEqual(json.loads(last[-1]["content"])["question"], text + "9")

    def test_plan_model_effort_catalog_and_stream(self):
        seen = []

        @contextmanager
        def req(url, token, body):
            seen.append(body)
            yield io.BytesIO(
                b'data: {"type":"response.output_text.delta","delta":"{\\"answer\\":\\"ok\\"}"}\ndata: {"type":"response.completed"}\n'
            )

        info: dict = {
            "slug": provider.ASTRA,
            "visibility": "list",
            "context_window": 272000,
            "max_context_window": 872000,
            "supported_reasoning_levels": [{"effort": "high"}],
        }
        catalog = {"models": [{"slug": "other", "visibility": "list"}, info]}
        with (
            patch.object(provider, "fetch", return_value=catalog),
            patch.object(provider, "plan_token", return_value="fixture"),
            patch.object(provider, "request", req),
        ):
            m = provider.Model("plan")
            self.assertEqual(m.window, 872000)
            self.assertEqual(m("test", {"history": [("q", "a")], "question": "follow up"}), {"answer": "ok"})
            self.assertEqual(seen[0]["model"], "gpt-6.3-astra")
            self.assertEqual(seen[0]["reasoning"], {"effort": "high"})
            self.assertFalse(seen[0]["store"])
            self.assertEqual([m["role"] for m in seen[0]["input"]], ["user", "assistant", "user"])
            info["supported_reasoning_levels"].append({"effort": "adaptive"})
            self.assertEqual(provider.Model("plan").effort, "adaptive")
            with self.assertRaises(provider.ProviderError):
                provider.Model("plan", "unavailable")

    def test_saved_history_reconnect_incremental_pages_and_clear(self):
        logs = []
        seen = []

        def game(name, args):
            self.assertEqual(name, "history")
            start = args["start"]
            logs.append(start)
            return {
                "start": start,
                "rows": [{"question": "Q" + str(start), "answer": "A", "client": "private"}],
            }

        def model(prompt, data):
            seen.append(conversation.messages(data))
            return {"answer": "A"}

        def turn(bot, last, first=3):
            cursor = {"first": first, "last": last, "summary": "earlier" if first > 1 else ""}
            bot.turn({"question": "Q" + str(last + 1), "dialog": cursor}, {"ip": "private"}, game)

        bot = agent.Agent(model)
        turn(bot, 4)
        turn(bot, 5)
        self.assertEqual(logs, [3, 4, 5])
        turn(agent.Agent(model), 5)
        self.assertEqual(logs, [3, 4, 5, 3, 4, 5])
        self.assertEqual(seen[-1], seen[-2])
        self.assertIn("earlier", str(seen[-1]))
        self.assertNotIn("private", str(seen))
        turn(agent.Agent(model), 0, 1)
        self.assertEqual(len(seen[-1]), 1)
        self.assertNotIn("earlier", str(seen[-1]))

    def test_auto_compact_oldest_keep_recent_save_and_recover(self):
        turns = [("first map " + str(i), "factory " * 450) for i in range(16)]
        saved = []

        def game(name, args):
            self.assertEqual(name, "compact")
            saved.append(args)
            return {"first": args["through"] + 1}

        def model(prompt, data):
            self.assertEqual(prompt, conversation.SUMMARY)
            self.assertIn("first map 0", str(data))
            self.assertLessEqual(conversation.cost(prompt, data), 5400)
            return {"answer": "Keep first map 0, target 120 gears/min."}

        memory = conversation.Conversation()
        memory.saved = True
        memory.history = turns.copy()
        ready = memory.fit(model, "instructions", {"question": "what was the goal?"}, game, 6000)
        self.assertEqual(saved, [{"through": 16 - len(ready["history"]), "summary": ready["summary"]}])
        self.assertLess(len(ready["history"]), 16)
        self.assertEqual(ready["history"][-1], turns[-1])
        self.assertLessEqual(conversation.cost("instructions", ready), 5400)
        self.assertIn("120 gears", conversation.messages(ready)[0]["content"])
        self.assertEqual(
            memory.fit(self.fail, "instructions", {"question": "again"}, self.fail, 6000)["history"],
            ready["history"],
        )

    def test_failed_compaction_is_non_destructive_and_rejected_input_is_explicit(self):
        memory = conversation.Conversation()
        memory.saved = True
        old = [("a " * 11000, "b")]
        memory.history = old.copy()
        with self.assertRaises(ValueError):
            memory.fit(lambda *_: {"answer": ""}, "ask", {"question": "next"}, self.fail, 3000)
        self.assertEqual(memory.history, old)
        with self.assertRaises(ValueError):
            memory.fit(
                lambda *_: {"answer": "summary"}, "ask", {"question": "next"}, lambda *_: {"first": 14}, 3000
            )
        self.assertEqual(memory.history, old)
        self.assertEqual(memory.first, 1)
        with self.assertRaises(conversation.TooLong):
            memory.fit(self.fail, "ask", {"question": "long " * 10000}, self.fail, 3000)
        self.assertEqual(memory.history, old)

    def test_provider_rejection_retries_inference_without_repeating_tool(self):
        probes = []
        attempts = []

        def model(prompt, data):
            if not data["results"]:
                return {"tool": "map_area", "args": {"x": 2000.5, "y": -411.5}}
            attempts.append(data["results"][0])
            if len(attempts) == 1:
                raise provider.ContextExceeded
            return {"answer": "done"}

        def game(name, args):
            probes.append((name, args))
            return {"rows": []}

        bot = agent.Agent(model)
        reply = bot.turn({"question": "Check this location."}, {"world_view": True}, game)
        self.assertEqual(reply, "done")
        self.assertEqual(probes, [("map_area", {"x": 2000.5, "y": -411.5})])
        self.assertEqual(len(attempts), 2)
        self.assertEqual(bot.window, 654000)

    def test_escaped_long_reply_over_many_packets(self):
        class Stream:
            def __init__(self):
                self.calls = []

            def write(self, raw):
                if len(raw) > 48001:
                    raise AssertionError
                self.calls.append(json.loads(raw))

            def flush(self):
                pass

            def readline(self, limit):
                return b'{"ok":true,"data":{"sent":true}}\n'

        s = Stream()
        tunnel = commander.Tunnel(s)
        tunnel.session = "0" * 32
        text = '⚙\n"\\Текст\x01' * 12000
        self.assertTrue(tunnel.call("reply", {"message": text})["sent"])
        self.assertGreater(len(s.calls), 2)
        for i, r in enumerate(s.calls, 1):
            self.assertEqual(r["cmd"], "text_part")
            self.assertEqual(r["args"]["index"], i)
            self.assertEqual(r["args"]["final"], i == len(s.calls))
            self.assertEqual(r["session"], tunnel.session)
        self.assertEqual("".join(r["args"]["message"] for r in s.calls), text)


class MapTests(unittest.TestCase):
    def test_map_tools_are_scoped_and_filtered(self):
        calls = []

        def game(name, query):
            calls.append((name, query))
            if name == "world":
                return {"rows": [{"surface": 2, "name": "private", "charted": 20}]}
            if name == "map_area":
                return {"rows": [{"x": 50, "visible": False, "resources": {"iron-ore": 42}}]}
            return {
                "rows": [
                    {
                        "x": 5000,
                        "name": "iron-chest",
                        "contents": {"iron-plate": 8},
                        "ip": "private",
                        "label": "private",
                    }
                ],
                "total": 86,
                "next_offset": 80,
                "by_name": {"iron-chest": 86},
                "headers": "private",
            }

        ctx = agent.context(
            {"surface": "nauvis", "surface_index": 1, "world_view": True, "version": "private"}
        )
        out = agent.facts("map_search", {"surface": 2, "type": "container", "approve": True}, game, ctx)
        self.assertEqual(calls, [("map_search", {"surface": 2, "type": "container"})])
        self.assertEqual(out["rows"][0]["contents"], {"iron-plate": 8})
        self.assertEqual(out["next_offset"], 80)
        world = agent.facts("world", {}, game, ctx)
        self.assertEqual(world["rows"][0]["name"], "custom")
        self.assertNotIn("private", str([ctx, out, world]))
        fog = agent.facts("map_area", {"x": 50, "y": 50}, game, ctx)
        self.assertNotIn("resources", fog["rows"][0])
        for tool, query in (
            ("map_area", {"x": 0}),
            ("map_search", {"surface": True}),
            ("map_search", {"type": "bad name"}),
            ("map_chunks", {"offset": -1}),
            ("statistics", {"period": "anything"}),
        ):
            with self.assertRaises(ValueError):
                agent.facts(tool, query, self.fail, ctx)
        with self.assertRaises(ValueError):
            agent.facts("world", {}, self.fail, {})

    def test_cross_surface_stats_and_follow_up(self):
        def model(prompt, data):
            if not data["results"]:
                return {
                    "tool": "statistics",
                    "args": {"surface": 4, "group": "fluids", "period": "one_hour", "items": ["water"]},
                }
            self.assertEqual(data["results"][0]["result"]["rows"][0]["output_per_min"], 42)
            return {"answer": "42 per minute."}

        def game(name, args):
            self.assertEqual(name, "statistics")
            self.assertEqual(
                args, {"surface": 4, "group": "fluids", "period": "one_hour", "items": ["water"]}
            )
            return {"surface": 4, "rows": [{"name": "water", "output_per_min": 42}]}

        result = agent.Agent(model).turn(
            {"question": "How much water did we consume?"}, {"world_view": True}, game
        )
        self.assertEqual(result, "42 per minute.")
