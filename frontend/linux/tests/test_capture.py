import os
import re
import subprocess
import threading
import time
import unittest
from unittest import mock

from jarvis.capture import RATE, Capture, Stream
from jarvis.server import Refused


class FakeServer:
    def __init__(self, refusals=0):
        self.posts, self.reports, self.refusals = [], [], refusals

    def connection(self):
        return mock.Mock()

    def send(self, _, method, path, body):
        if self.refusals:
            self.refusals -= 1
            raise Refused("No.")
        self.posts.append((float(re.search(r"at=([\d.]+)", path)[1]), len(body) // 2))

    def request(self, method, path, body):
        self.reports.append(body)


class PumpTest(unittest.TestCase):
    def pump(self, feed):
        """Runs the part between the recorder and the server on what `feed` writes."""
        source, sink = os.pipe()
        server, stream = FakeServer(), Stream.__new__(Stream)
        stream._server, stream._route, stream._stopped = server, "/session/audio/me", threading.Event()
        pump = threading.Thread(target=lambda: self.assertRaises(OSError, stream._pump, source, None))
        pump.start()
        feed(lambda seconds: os.write(sink, bytes(int(seconds * RATE) * 2)))
        os.close(sink)
        pump.join()
        os.close(source)
        return server.posts

    def assert_unbroken(self, posts):
        for (at, samples), (following, _) in zip(posts, posts[1:]):
            self.assertAlmostEqual(following, at + samples / RATE, delta=0.005)

    def test_times_follow_the_samples_and_not_the_scheduler(self):
        def feed(write):
            for index in range(20):
                write(0.05)
                time.sleep(0.02 if index % 2 else 0.08)

        begun = time.time()
        posts = self.pump(feed)
        self.assert_unbroken(posts)
        self.assertAlmostEqual(posts[0][0], begun - 0.05, delta=0.03)
        self.assertAlmostEqual(sum(samples for _, samples in posts) / RATE, 1, delta=0.05)

    def test_a_silent_device_still_counts_as_connected(self):
        def feed(write):
            write(0.1)
            time.sleep(1)
            write(0.1)

        posts = self.pump(feed)
        self.assert_unbroken(posts)
        self.assertAlmostEqual(sum(samples for _, samples in posts) / RATE, 1.1, delta=0.15)

    def test_after_a_sleep_time_goes_on_from_now(self):
        now, slept = time.time, [0]

        def feed(write):
            write(0.1)
            time.sleep(0.1)
            slept[0] = 3600
            time.sleep(0.8)

        with mock.patch("jarvis.capture.time.time", lambda: now() + slept[0]):
            posts = self.pump(feed)
        self.assertLess(max(samples for _, samples in posts) / RATE, 1)
        self.assertAlmostEqual(posts[-1][0], now() + 3600, delta=1)


class StreamTest(unittest.TestCase):
    def test_a_refused_chunk_is_not_the_end(self):
        server, start = FakeServer(refusals=1), subprocess.Popen
        with mock.patch("jarvis.capture.subprocess.Popen", lambda _, **options: start(["cat", "/dev/zero"], **options)):
            stream = Stream(server, "them", "speakers.monitor")
            deadline = time.time() + 5
            while not server.posts and time.time() < deadline:
                time.sleep(0.05)
            stream.stop()
            stream.join(5)
        self.assertTrue(server.posts)
        self.assertFalse(stream.is_alive())


class RestartTest(unittest.TestCase):
    """The sound server goes away during a session, and with it the subscription to its events."""

    def setUp(self):
        self.microphone, self.speakers, self.subscriptions = "desk", "speakers", []
        start = subprocess.Popen

        def run(command, **options):
            process = start(["sleep", "60"], **options)
            if command[0] == "pactl":
                self.subscriptions.append(process)
            return process

        def answer(question, *_):
            return {"get-default-source": self.microphone, "get-default-sink": self.speakers}.get(question, "")

        for patch in (mock.patch("jarvis.capture.subprocess.Popen", run), mock.patch("jarvis.capture._pactl", answer)):
            patch.start()
            self.addCleanup(patch.stop)
        self.server = FakeServer()
        self.capture = Capture(self.server)
        self.capture.start()
        self.wait_for(lambda: self.recorded() == {"me": "desk", "them": "speakers.monitor"})
        self.server.reports.clear()

    def tearDown(self):
        self.capture.stop()
        for thread in threading.enumerate():
            if isinstance(thread, Stream):
                thread.join(5)

    def recorded(self):
        return {name: stream.device for name, stream in self.capture._streams.items()}

    def wait_for(self, condition):
        deadline = time.time() + 5
        while not condition() and time.time() < deadline:
            time.sleep(0.05)
        self.assertTrue(condition(), (self.recorded(), self.server.reports))

    def restart(self):
        """It answers again before it has found any devices."""
        self.microphone, self.speakers = "auto_null.monitor", "auto_null"
        self.subscriptions[-1].terminate()
        time.sleep(0.8)

    def test_new_devices_are_followed_after_it(self):
        self.restart()
        self.microphone = self.speakers = "headset"
        self.wait_for(lambda: self.recorded() == {"me": "headset", "them": "headset.monitor"})
        self.assertFalse([report for report in self.server.reports if "unavailable" in report])
        self.assertEqual(len(self.subscriptions), 2)

    def test_a_microphone_that_stays_away_is_reported(self):
        with mock.patch("jarvis.capture.RESTART", 1):
            self.restart()
            self.wait_for(lambda: any("unavailable" in report for report in self.server.reports))

    def test_a_session_that_ends_meanwhile_leaves_nothing_behind(self):
        self.restart()
        self.capture.stop()
        time.sleep(0.8)
        self.assertEqual((len(self.subscriptions), self.recorded()), (1, {}))


if __name__ == "__main__":
    unittest.main()
