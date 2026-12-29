"""Runs `jarvis-server` and speaks its routes. See server/API.md."""

import http.client
import json
import os
import subprocess
import sys
import threading
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from urllib.parse import urlsplit

from gi.repository import GLib

PACKAGE = Path(__file__).resolve().parent
PLACES = [
    PACKAGE.parent / "bin/jarvis-server",  # installed
    PACKAGE.parents[2] / "server/.build/release/jarvis-server",  # built in the repository
]


class Refused(Exception):
    """The server said no. The text can be shown to the user as it is."""


class Server:
    """`on_event` gets every event and `on_lost` the end of the connection, both on the main thread."""

    def __init__(self, on_event, on_lost):
        self._on_event, self._on_lost = on_event, on_lost
        self._address = self._token = self._process = None
        self._closing = threading.Event()
        self._pool = ThreadPoolExecutor(4, "request")
        self._listener = threading.Thread(target=self._listen, daemon=True)

    def start(self):
        self._listener.start()

    def close(self):
        """The server stops once its stdin closes."""
        self._closing.set()
        if self._process:
            self._process.stdin.close()
            try:
                self._process.wait(5)
            except subprocess.TimeoutExpired:
                self._process.kill()

    def connection(self, timeout=15):
        if not self._address:
            raise ConnectionError("There is no server.")
        return http.client.HTTPConnection(self._address, timeout=timeout)

    def send(self, connection, method, path, body=None):
        """One request on a connection of the caller's, for streams that keep theirs open."""
        if body is not None and not isinstance(body, bytes):
            body = json.dumps(body).encode()
        connection.request(method, path, body, {"Authorization": f"Bearer {self._token}"})
        response = connection.getresponse()
        data = response.read()
        is_json = response.headers.get_content_type() == "application/json"
        answer = json.loads(data) if is_json else data
        if response.status >= 400:
            raise Refused(answer["error"]["message"] if is_json else response.reason)
        return answer

    def request(self, method, path, body=None, timeout=15):
        """Waits for the answer, so never on the main thread."""
        connection = self.connection(timeout)
        try:
            return self.send(connection, method, path, body)
        finally:
            connection.close()

    def call(self, method, path, body=None, done=None, failed=None, timeout=15):
        """Like `request`, but answers on the main thread."""

        def work():
            try:
                answer = self.request(method, path, body, timeout)
            except (Refused, OSError, http.client.HTTPException) as error:
                text = str(error) if isinstance(error, Refused) else "Jarvis isn't answering. Try again in a moment."
                if failed:
                    _on_main_thread(failed, text)
            else:
                if done:
                    _on_main_thread(done, answer)

        self._pool.submit(work)

    def _listen(self):
        """Keeps a server running and passes its events on for as long as the app runs."""
        pause = 1
        while not self._closing.is_set():
            problem = "The connection to Jarvis was lost."
            try:
                self._find()
                connection = self.connection(timeout=40)  # it speaks at least every 15 seconds
                connection.request("GET", "/events", headers={"Authorization": f"Bearer {self._token}"})
                for line in connection.getresponse():
                    _on_main_thread(self._on_event, json.loads(line))
                    pause = 1
            except (OSError, ValueError, http.client.HTTPException) as error:
                problem = str(error)
                print("jarvis:", problem, file=sys.stderr)
            if not self._closing.is_set():
                _on_main_thread(self._on_lost, problem)
            self._closing.wait(pause)
            pause = min(pause * 2, 30)

    def _find(self):
        if self._process and self._process.poll() is None:
            return
        # Never the old address: another program may own that port by now.
        self._address = self._token = None
        program = os.environ.get("JARVIS_SERVER") or next((path for path in PLACES if path.exists()), None)
        if not program:
            raise FileNotFoundError("jarvis-server isn't built. Run frontend/linux/build.sh first.")
        # Its log quotes the conversation, and a desktop keeps what its programs print.
        log = None if sys.stderr and sys.stderr.isatty() else subprocess.DEVNULL
        self._process = subprocess.Popen([program], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=log)
        found = json.loads(self._process.stdout.readline() or "null")
        if not found:
            raise ChildProcessError("Its server doesn't run. Start Jarvis in a terminal to see why.")
        self._address, self._token = urlsplit(found["url"]).netloc, found["token"]


def _on_main_thread(run, value):
    def once():  # GLib would repeat whatever returns something true.
        run(value)

    GLib.idle_add(once)
