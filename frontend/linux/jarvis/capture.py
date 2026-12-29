"""Records the microphone and the speakers with PulseAudio's tools and streams both to the server."""

import http.client
import json
import os
import select
import subprocess
import threading
import time

from .server import Refused

RATE = 48_000
CHUNK = RATE // 20  # samples in 50 ms
SILENCE_AFTER = 0.3
RESTART = 10  # seconds a restarted sound server gets to find a microphone; after 12 without sound, the session ends anyway


class Capture:
    """Follows the default devices for as long as a session is live."""

    def __init__(self, server):
        self._server = server
        self._streams = {}
        self._watcher = None
        self._lock = threading.Lock()

    def start(self):
        if self._watcher:
            return
        self._watcher = subprocess.Popen(["pactl", "subscribe"], stdout=subprocess.PIPE, env=_C, text=True)
        threading.Thread(target=self._watch, args=(self._watcher,), daemon=True).start()

    def stop(self):
        with self._lock:
            watcher, self._watcher = self._watcher, None
            streams, self._streams = self._streams, {}
        if watcher:
            watcher.terminate()
        for stream in streams.values():
            stream.stop()

    def _watch(self, watcher):
        self._follow(watcher)
        with watcher:
            for line in watcher.stdout:
                if " on server" in line or " on card" in line:
                    self._follow(watcher)
        self._start_over(watcher)

    def _start_over(self, watcher):
        """The subscription ends when the sound server restarts, which then needs a moment to find its devices."""
        deadline = time.monotonic() + RESTART
        while watcher is self._watcher and time.monotonic() < deadline:
            time.sleep(0.5)
            if _is_microphone(_pactl("get-default-source")):
                break
        with self._lock:
            if watcher is self._watcher:
                self._watcher = None
                self.start()

    def _follow(self, watcher):
        """Records from what are the default devices now."""
        microphone, speakers = _pactl("get-default-source"), _pactl("get-default-sink")
        wanted = {"me": microphone, "them": speakers and speakers + ".monitor"}
        with self._lock:
            if watcher is not self._watcher:
                return
            changed = {name: device for name, device in wanted.items()
                       if name not in self._streams or self._streams[name].device != device}
            if not changed:
                return
            if not _is_microphone(microphone):
                self._report(unavailable="No microphone is connected. Connect one and press Start.")
                return
            self._report(recovering=True, microphone=_placement(microphone))
            for name, device in changed.items():
                if name in self._streams:
                    self._streams[name].stop()
                self._streams[name] = Stream(self._server, name, device)
            self._report(recovering=False)

    def _report(self, **what):
        try:
            self._server.request("POST", "/session/capture", what)
        except (Refused, OSError, http.client.HTTPException):
            pass  # The session ended; its state event stops this capture.


class Stream(threading.Thread):
    """One device, from `parec` to the server."""

    def __init__(self, server, name, device):
        super().__init__(name=f"audio-{name}", daemon=True)
        self.device = device
        self._server, self._route = server, f"/session/audio/{name}"
        self._stopped = threading.Event()
        self.start()

    def stop(self):
        self._stopped.set()

    def run(self):
        connection = self._server.connection()
        while not self._stopped.is_set():
            recorder = subprocess.Popen(
                ["parec", "--raw", "--format=s16le", f"--rate={RATE}", "--channels=1", "--latency-msec=40",
                 "--client-name=Jarvis", f"--device={self.device}"],
                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
            try:
                self._pump(recorder.stdout.fileno(), connection)
            except (Refused, OSError, http.client.HTTPException):  # If the session is over, `stop` comes next.
                connection.close()
                self._stopped.wait(0.5)
            finally:
                recorder.terminate()
                recorder.stdout.close()
                recorder.wait()
        connection.close()

    def _pump(self, source, connection):
        """Posts what was recorded until the recorder ends."""
        pending, clock = bytearray(), None
        while not self._stopped.is_set():
            if select.select([source], [], [], SILENCE_AFTER)[0]:
                data = os.read(source, 1 << 16)
                if not data:
                    raise OSError("the recorder ended")
                pending += data
            elif clock:
                # An idle device may send nothing at all, but the server takes a pause for a lost device.
                missing = int((time.time() - clock) * RATE) - len(pending) // 2
                if not 0 <= missing <= RATE:
                    missing = CHUNK  # The computer slept or its clock was set, so time goes on from here.
                pending += bytes(missing * 2)
            else:
                continue
            samples = len(pending) // 2
            if samples < CHUNK:
                continue
            begun = time.time() - samples / RATE
            # Counting samples keeps time without the scheduler's jitter; only real gaps move the clock.
            if clock is None or abs(begun - clock) > 0.25:
                clock = begun
            clock += (begun - clock) * 0.01
            self._server.send(connection, "POST", f"{self._route}?at={clock:.4f}", bytes(pending[:samples * 2]))
            del pending[:samples * 2]
            clock += samples / RATE


_C = {**os.environ, "LC_ALL": "C"}


def _pactl(*arguments):
    return subprocess.run(["pactl", *arguments], capture_output=True, text=True, env=_C).stdout.strip()


def _is_microphone(source):
    """Without any microphone, PulseAudio offers the sound of the speakers instead."""
    return bool(source) and not source.endswith(".monitor")


def _placement(device):
    """Whether the microphone sits at the mouth or on the desk, which picks the noise reduction."""
    try:
        sources = json.loads(_pactl("--format=json", "list", "sources"))
    except ValueError:
        return None
    source = next((source for source in sources if source["name"] == device), None)
    if not source:
        return None
    properties = source.get("properties", {})
    kind = " ".join([properties.get("device.form_factor", ""), source.get("active_port") or ""]).lower()
    worn = properties.get("device.api") == "bluez" or any(word in kind for word in ("headset", "headphone", "hands-free"))
    return "near" if worn else "far"
