"""Stands in for OpenAI, so Jarvis can be tried and tested without a key or a cost.

    python3 -m tests.fake_openai 8123
    JARVIS_FAKE_PROVIDER=8123 JARVIS_SERVER=../../server/.build/debug/jarvis-server python3 -m jarvis

It takes any key with "good" in it, hears a sentence whenever someone made a sound, and answers with the replies below.
With documents chosen under References, it searches them before the first reply and names what it found.
"""

import array
import asyncio
import base64
import hashlib
import json
import struct
import sys

RATE = 24_000
HEARD = ["Can you find two numbers that add up to a target?", "Could it be faster?", "Now sketch it as a service."]
REPLIES = [
    ("One pass with a hash map: look up target − n before storing n.",
     "Store each value's index as you go and check whether its **complement** is there.\n\n```python\ndef two_sum(nums, target):\n"
     "    seen = {}\n    for i, n in enumerate(nums):\n        if target - n in seen:\n            return [seen[target - n], i]\n"
     "        seen[n] = i\n```"),
    ("Name the trade-off out loud: memory for time.",
     "| Approach | Time | Space |\n|---|---|---|\n| Brute force | O(n²) | O(1) |\n| Hash map | O(n) | O(n) |\n\n"
     "1. Say the brute force first.\n2. Then trade memory for time."),
    ("Put the cache in front of the slow part, and let a queue absorb bursts.",
     "```mermaid\nflowchart TD\n  C[Client] --> A[API service]\n  A -->|hot keys| R[Redis cache]\n  A --> Q[Job queue]\n"
     "  Q -.-> D[Database]\n```"),
]

SEARCH = [
    ("load_tool", json.dumps({"name": "search_references"})),
    ("call_tool", json.dumps({"name": "search_references",
                              "arguments": json.dumps({"query": HEARD[0], "document_ids": None})})),
]


class FakeOpenAI:
    def __init__(self):
        self.pictures = self._replies = self._searches = 0

    async def serve(self, port):
        return await asyncio.start_server(self._connected, "127.0.0.1", port, limit=1 << 25)

    async def _connected(self, reader, writer):
        try:
            head, *lines = (await reader.readuntil(b"\r\n\r\n")).decode().split("\r\n")
            headers = {name.lower(): value for name, _, value in (line.partition(": ") for line in lines)}
            if "sec-websocket-key" in headers:
                await self._transcribe(reader, writer, headers["sec-websocket-key"])
            elif head.startswith("GET"):
                await self._check_key(writer, "good" in headers.get("authorization", ""))
            else:
                await self._reply(writer, json.loads(await reader.readexactly(int(headers["content-length"]))))
        except (asyncio.IncompleteReadError, ConnectionError):
            pass
        finally:
            writer.close()

    async def _check_key(self, writer, is_good):
        body = b'{"data":[]}' if is_good else b'{"error":{"message":"Incorrect API key.","code":"invalid_api_key"}}'
        writer.write(b"HTTP/1.1 %s\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s"
                     % (b"200 OK" if is_good else b"401 Unauthorized", len(body), body))
        await writer.drain()

    def _next_call(self, request):
        """Looks at the screen once, searches the documents once if there are any, and then speaks."""
        self.pictures += '"input_image"' in json.dumps(request["input"][-3:])
        if not self.pictures:
            return "capture_screen", "{}"
        offered = {tool["name"] for tool in request["tools"]}
        if "load_tool" in offered and self._searches < len(SEARCH):
            self._searches += 1
            return SEARCH[self._searches - 1]
        hint, detail = REPLIES[self._replies % len(REPLIES)]
        self._replies += 1
        result = str(request["input"][-1].get("output", ""))
        if result.startswith("References:"):
            hit = json.loads(result.partition("\n")[2])["hits"][0]
            detail = f"From **{hit['name']}**: {hit['text']}\n\n{detail}"
        return "speak", json.dumps({"hint": hint, "detail": detail})

    async def _reply(self, writer, request):
        async def send(event):
            data = f"event: {event['type']}\ndata: {json.dumps(event)}\n\n".encode()
            writer.write(b"%x\r\n%s\r\n" % (len(data), data))
            await writer.drain()

        name, arguments = self._next_call(request)
        call = {"type": "function_call", "id": "f", "call_id": "c", "name": name}
        writer.write(b"HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\n\r\n")
        await send({"type": "response.created", "response": {"id": "r", "status": "in_progress", "output": []}})
        await send({"type": "response.output_item.added", "output_index": 0, "item": {**call, "arguments": ""}})
        for start in range(0, len(arguments), 12):
            await send({"type": "response.function_call_arguments.delta", "item_id": "f", "output_index": 0,
                        "delta": arguments[start:start + 12]})
            await asyncio.sleep(0.01)
        item = {**call, "arguments": arguments}
        await send({"type": "response.output_item.done", "output_index": 0, "item": item})
        await send({"type": "response.completed", "response": {
            "id": "r", "object": "response", "status": "completed", "incomplete_details": None, "output": [item],
            "usage": {"input_tokens": 1, "input_tokens_details": {"cached_tokens": 0},
                      "output_tokens": 1, "output_tokens_details": {"reasoning_tokens": 0}}}})
        writer.write(b"0\r\n\r\n")
        await writer.drain()

    async def _transcribe(self, reader, writer, key):
        accept = base64.b64encode(hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest())
        writer.write(b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                     b"Sec-WebSocket-Accept: %s\r\n\r\n" % accept)

        def send(**event):
            _write_frame(writer, 1, json.dumps(event).encode())

        send(type="session.created", session={})
        item = heard = position = loud = quiet = 0
        async for message in _messages(reader, writer):
            event = json.loads(message)
            if event["type"] == "session.update":
                send(type="session.updated", session=event["session"])
            if event["type"] != "input_audio_buffer.append":
                continue
            samples = array.array("h", base64.b64decode(event["audio"]))
            seconds = len(samples) / RATE
            position += seconds
            if max(map(abs, samples), default=0) > 500:
                loud, quiet = loud + seconds, 0
            else:
                quiet += seconds
            if loud > 0.15 and not item:
                item = f"item_{heard}"
                send(type="input_audio_buffer.speech_started", item_id=item, audio_start_ms=int(max(0, position - 0.2) * 1000))
            elif item and quiet > 0.5:
                text = HEARD[heard % len(HEARD)]
                send(type="input_audio_buffer.speech_stopped", item_id=item, audio_end_ms=int((position - 0.4) * 1000))
                send(type="input_audio_buffer.committed", item_id=item)
                send(type="conversation.item.input_audio_transcription.delta", item_id=item, delta=text)
                send(type="conversation.item.input_audio_transcription.completed", item_id=item, transcript=text)
                item, heard, loud = 0, heard + 1, 0
            await writer.drain()


async def _messages(reader, writer):
    message = b""
    while True:
        first, second = await reader.readexactly(2)
        size = second & 0x7F
        if size > 125:
            size = int.from_bytes(await reader.readexactly(2 if size == 126 else 8))
        mask = await reader.readexactly(4)
        data = await reader.readexactly(size)
        data = (int.from_bytes(data) ^ int.from_bytes((mask * (size // 4 + 1))[:size])).to_bytes(size)
        match first & 0x0F:
            case 8:
                return
            case 9:
                _write_frame(writer, 10, data)
            case 0 | 1 | 2:
                message += data
                if first & 0x80:
                    yield message
                    message = b""


def _write_frame(writer, kind, data):
    size = len(data)
    length = bytes([size]) if size < 126 else b"\x7e" + struct.pack(">H", size) if size < 65_536 else b"\x7f" + struct.pack(">Q", size)
    writer.write(bytes([0x80 | kind]) + length + data)


async def _main():
    async with await FakeOpenAI().serve(int(sys.argv[1])) as server:
        await server.serve_forever()


if __name__ == "__main__":
    asyncio.run(_main())
