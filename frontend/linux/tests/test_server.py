import unittest

from gi.repository import GLib

from jarvis.server import Server


class CallTest(unittest.TestCase):
    def setUp(self):
        self.server, self.answers = Server(None, None), []

    def run_for_a_moment(self):
        loop = GLib.MainLoop()
        GLib.timeout_add(200, loop.quit)
        loop.run()

    def test_an_answer_arrives_once_whatever_is_done_with_it(self):
        self.server.request = lambda *_: "text"
        self.server.call("GET", "/sessions/1/export", done=lambda text: self.answers.append(text) or True)
        self.run_for_a_moment()
        self.assertEqual(self.answers, ["text"])

    def test_a_request_without_a_server_is_answered(self):
        self.server.call("POST", "/session", failed=self.answers.append)
        self.run_for_a_moment()
        self.assertEqual(self.answers, ["Jarvis isn't answering. Try again in a moment."])


if __name__ == "__main__":
    unittest.main()
