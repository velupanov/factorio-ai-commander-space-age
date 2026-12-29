"""The game is the authority for a turn revision, including during silent inference."""

import json
import socket
import threading
import unittest

import agent
import commander


class Game:
    def __init__(self):
        self.sent = []
        self.received = []
        self.revision = 0
        self.submitted = False
        self.interrupt = lambda _: False
        self.stopped = False

    def write(self, data):
        self.sent.append(json.loads(data))

    def flush(self):
        pass

    def readline(self, limit):
        result = self.process(self.sent[-1])
        return json.dumps({"ok": True, "data": result}).encode() + b"\n"

    def process(self, r):
        assert r["turn_id"] == 17
        cmd = r["cmd"]
        if not self.revision and self.interrupt(r):
            if self.stopped:
                return {"interrupted": True}
            self.revision = 2
        if r["revision"] != self.revision:
            return {
                "steered": True,
                "revision": self.revision,
                "steering": ["Только на севере", "Сначала покажи план"],
                "dialog": {"first": 1, "last": 0},
                "submitted": self.submitted,
            }
        self.received.append(r)
        if cmd == "answer_status":
            return {"active": True}
        if cmd == "propose":
            self.submitted = True
            return {"started": True, "queued": 1, "targets": 2}
        if cmd == "text_part":
            return {"received": r["args"]["index"]}
        if cmd == "reply":
            return {"sent": True}
        raise AssertionError(cmd)


class SteeringTests(unittest.TestCase):
    def execute(self, game, generate):
        class Model:
            fast_supported = True

            def __call__(self, prompt, data, *, fast, progress, control):
                assert fast
                return generate(data, progress, control)

        client = commander.Tunnel(game)
        bot = agent.Agent(Model())
        initial = {
            "turn_id": 17,
            "tier": "fast",
            "revision": 0,
            "question": "Поставь лазеры",
            "dialog": {"first": 1, "last": 0},
        }
        commander.handle_turn(client, bot, initial, {"long_chat": True, "turret_service": True})
        self.assertIsInstance(bot.model, Model)
        self.assertEqual(client.scope, {})
        self.assertEqual(bot.memory.history, [])
        return [r["args"]["message"] for r in game.received if r["cmd"] == "reply"]

    def test_silent_reasoning_can_be_interrupted(self):
        game = Game()
        seen = []
        waiting = threading.Event()
        stopped = threading.Event()

        def intercept(r):
            if r["args"].get("phase") == "reasoning":
                seen.append(r)
            return len(seen) == 2 and waiting.is_set()

        game.interrupt = intercept

        def generate(data, progress, control):
            if "steering" in data:
                self.assertEqual(data["question"], "Поставь лазеры")
                self.assertEqual(data["steering"], ["Только на севере", "Сначала покажи план"])
                self.assertTrue(stopped.wait(1))
                return {"answer": "План"}
            progress("reasoning")
            control.attach(worker)
            worker.settimeout(4)
            waiting.set()
            self.assertEqual(worker.recv(1), b"")
            stopped.set()
            return {"tool": "propose_turrets", "args": {}}

        worker, peer = socket.socketpair()
        with worker, peer:
            self.assertEqual(self.execute(game, generate), ["План"])
        self.assertTrue(stopped.is_set())
        self.assertFalse(game.submitted)
        self.assertIn("steering", [r["args"].get("phase") for r in game.sent])

    def test_correct_during_multipart_response(self):
        game = Game()
        game.interrupt = lambda r: r["cmd"] == "text_part" and r["args"]["index"] == 2

        def generate(data, progress, control):
            return {"answer": "Новый ответ" if "steering" in data else "старый" * 10000}

        self.assertEqual(self.execute(game, generate), ["Новый ответ"])
        chunks = [r for r in game.received if r["cmd"] == "text_part"]
        self.assertEqual(len(chunks), 1)
        self.assertFalse(chunks[0]["args"]["final"])

    def test_order_does_not_repeat_after_followup(self):
        game = Game()
        game.interrupt = lambda r: r["args"].get("phase") == "request" and r["args"].get("step") == 2

        def generate(data, progress, control):
            if "steering" in data:
                self.assertTrue(data["order_sent"])
                self.assertTrue(data["results"][0]["result"]["started"])
                if len(data["results"]) == 2:
                    self.assertIn("error", data["results"][1]["result"])
                    return {"answer": "Заказ уже принят"}
            return {"tool": "propose_turrets", "args": {}}

        self.assertEqual(self.execute(game, generate), ["Заказ уже принят"])
        self.assertEqual(len([r for r in game.sent if r["cmd"] == "propose"]), 1)

    def test_stop_at_submission_discards_the_action(self):
        game = Game()
        game.interrupt = lambda r: r["cmd"] == "propose"
        game.stopped = True
        self.assertEqual(self.execute(game, lambda *_: {"tool": "propose_turrets", "args": {}}), [])
        self.assertFalse(game.submitted)
