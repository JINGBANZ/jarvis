import array
import asyncio
import os
import queue
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

from gi.repository import GLib

from jarvis.capture import RATE
from jarvis.server import Refused, Server
from tests.fake_openai import REPLIES, FakeOpenAI

# Only a debug build can be pointed at a fake provider.
PROGRAM = Path(__file__).resolve().parents[3] / "server/.build/debug/jarvis-server"


@unittest.skipUnless(PROGRAM.exists(), "needs `swift build --package-path server`")
class SessionTest(unittest.TestCase):
    """A whole session with the real server and this app's own connection to it."""

    def setUp(self):
        self.provider, self.events, ports = FakeOpenAI(), queue.Queue(), queue.Queue()

        async def serve():
            server = await self.provider.serve(0)
            ports.put(server.sockets[0].getsockname()[1])
            await server.serve_forever()

        threading.Thread(target=asyncio.run, args=[serve()], daemon=True).start()
        home = tempfile.TemporaryDirectory()
        self.addCleanup(home.cleanup)
        self.home = Path(home.name)
        # Events come straight to the test, which has no main loop.
        for patch in (mock.patch.dict(os.environ, HOME=home.name, XDG_CONFIG_HOME=home.name, XDG_DATA_HOME=home.name,
                                      JARVIS_SERVER=str(PROGRAM), JARVIS_FAKE_PROVIDER=str(ports.get(timeout=5)), OPENAI_API_KEY=""),
                      mock.patch.object(GLib, "idle_add", lambda run, *values: run(*values))):
            patch.start()
            self.addCleanup(patch.stop)
        self.server = Server(self.events.put, lambda problem: self.events.put({"type": "lost", "problem": problem}))
        self.addCleanup(self.server.close)
        self.server.start()

    def wait_for(self, kind, matches=lambda event: True):
        deadline = time.time() + 20
        while time.time() < deadline:
            event = self.events.get(timeout=20)
            self.assertNotEqual(event["type"], "lost", event)
            if event["type"] == kind and matches(event):
                return event
        self.fail(f"no such {kind}")

    def speak(self, stream, stopped):
        """Three seconds of a tone, then silence, posted in real time."""
        tone = array.array("h", [3000 if index // 100 % 2 else -3000 for index in range(RATE // 20)]).tobytes()
        connection, begun, count = self.server.connection(), time.time(), 0
        while not stopped.is_set():
            chunk = tone if stream == "them" and 20 < count < 80 else bytes(len(tone))
            time.sleep(max(0, begun + (count + 1) / 20 - time.time()))
            self.server.send(connection, "POST", f"/session/audio/{stream}?at={begun + count / 20:.3f}", chunk)
            count += 1
        connection.close()

    def talk(self):
        """A session in which someone asks a question. Returns the first reply."""
        self.server.request("POST", "/session", {"microphone": "far"})
        self.wait_for("state", lambda state: "session" in state)
        stopped = threading.Event()
        speakers = [threading.Thread(target=self.speak, args=[stream, stopped], daemon=True) for stream in ("me", "them")]
        for speaker in speakers:
            speaker.start()
        self.wait_for("state", lambda state: state["status"] == "ready")
        self.wait_for("transcript", lambda transcript: any(row["speaker"] == "them" for row in transcript["rows"]))
        picture = self.wait_for("screen_request")
        self.server.request("POST", f"/session/screens/{picture['id']}", {"image": "/9j/4AAQSkZJRg=="})
        reply = self.wait_for("reply", lambda reply: reply["final"])
        stopped.set()
        for speaker in speakers:
            speaker.join()
        return reply

    def test_from_the_first_key_to_a_reply_about_the_screen(self):
        self.assertTrue(self.wait_for("settings")["needs_key"])
        self.server.request("PUT", "/credentials/openAIAPIKey", {"key": "good"})
        self.assertFalse(self.wait_for("settings")["needs_key"])
        self.assertEqual(self.server.request("POST", "/credentials/openAIAPIKey/check", {})["verdict"], "accepted")

        reply = self.talk()
        hint, detail = REPLIES[0]
        self.assertEqual((reply["hint"], reply["detail"]), (hint, detail))
        self.assertEqual(self.provider.pictures, 1)

        self.server.request("DELETE", "/session")
        self.wait_for("state", lambda state: state["status"] == "stopped")
        with self.assertRaises(Refused):
            self.server.request("POST", "/session/ask", {"kind": "hint"})
        session, = self.server.request("GET", "/sessions")["sessions"]
        entries = self.server.request("GET", f"/sessions/{session['id']}")["entries"]
        self.assertIn(hint, [entry["message"] for entry in entries])

    def test_a_reply_uses_a_document_chosen_under_references(self):
        self.wait_for("settings")
        self.server.request("PUT", "/credentials/openAIAPIKey", {"key": "good"})
        document = self.home / "notes.md"
        document.write_text("# Interview\n\nTo find two numbers that add up to a target, sort them first.")
        self.server.request("PATCH", "/settings", {"references": {"sources": [str(document)]}})
        detail = self.talk()["detail"]
        self.assertIn("From **notes.md**", detail)
        self.assertIn("sort them first", detail)


if __name__ == "__main__":
    unittest.main()
