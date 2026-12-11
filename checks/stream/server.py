"""A stand-in for the OpenAI API's POST /v1/chat/completions,
/v1/responses, /v1/audio/speech, /v1/audio/transcriptions,
/v1/images/generations, /v1/images/edits and /v1/agents/sessions, and
for its uploads in parts, for checks/stream.

python3 server.py PORT. The request's model (an agent session's
agent_id) picks the answer:
  stream       a stream, sent 5 bytes at a time
  error        the start of a stream, then an error
  cut          a stream that ends early (before [DONE], or before
               response.completed)
  whole        the whole answer as JSON (a request without stream)
  unavailable  a 503 with an error body
  open         (agent sessions) a stream that goes on after the
               session is idle, for 5 seconds: GET
               /v1/debug/last-agent-stream says, once it is over,
               whether the client closed it first
Each answer is checked against the request: the key (Authorization:
Bearer test), the Agents API's OpenAI-Beta header, and, but for whole,
"stream": true ("stream_format": "sse" for speech). A mismatch is a 400
that says what is wrong.

Uploads: their parts are put together, in the order of the ids that
complete them, into a file whose status_details is its contents. The
second part of a file named bad.bin is refused (400), and so is the
completion of a file named unfinished.txt, and, as the API does, a
part beyond the upload's size. GET
/v1/debug/last-upload is the status of the last upload, such as
cancelled.
"""

import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

CHUNK = {"id": "chatcmpl-1", "object": "chat.completion.chunk", "created": 1700000000, "model": "test"}


def chunk(delta, finish=None, **extra):
    c = dict(CHUNK, choices=[{"index": 0, "delta": delta, "logprobs": None, "finish_reason": finish}])
    c.update(extra)
    return "data: %s\n\n" % json.dumps(c)


def chat_stream():
    return [
        chunk({"role": "assistant", "content": ""}),
        chunk({"content": "Hello"}),
        chunk({"content": " there"}),
        chunk({}, "stop"),
        "data: %s\n\n" % json.dumps(dict(CHUNK, choices=[], usage={"prompt_tokens": 5, "completion_tokens": 2, "total_tokens": 7})),
    ]


def chat_whole():
    return dict(CHUNK, object="chat.completion", choices=[
        {"index": 0, "message": {"role": "assistant", "content": "Hello there", "refusal": None},
         "logprobs": None, "finish_reason": "stop"}], usage={"prompt_tokens": 5, "completion_tokens": 2, "total_tokens": 7})


def response(status, output):
    return {"id": "resp_1", "object": "response", "access_programs": None, "created_at": 1700000000, "status": status,
            "error": None, "incomplete_details": None, "instructions": None, "model": "test", "output": output,
            "parallel_tool_calls": True, "temperature": 1.0, "tool_choice": "auto", "tools": [], "top_p": 1.0,
            "metadata": {}, "usage": None}


MESSAGE = {"id": "msg_1", "type": "message", "status": "completed", "role": "assistant",
           "content": [{"type": "output_text", "text": "Hello there", "annotations": [], "logprobs": []}]}


def event(data):
    return "event: %s\ndata: %s\n\n" % (data["type"], json.dumps(data))


def responses_start():
    return [
        event({"type": "response.created", "response": response("in_progress", []), "sequence_number": 0}),
        event({"type": "response.output_text.delta", "item_id": "msg_1", "output_index": 0, "content_index": 0,
               "delta": "Hello", "logprobs": [], "sequence_number": 1}),
        event({"type": "response.output_text.delta", "item_id": "msg_1", "output_index": 0, "content_index": 0,
               "delta": " there", "logprobs": [], "sequence_number": 2}),
    ]


def speech_events():
    return [
        event({"type": "speech.audio.delta", "audio": "SGVsbG8g"}),
        event({"type": "speech.audio.delta", "audio": "dGhlcmU="}),
    ]


SPEECH_DONE = {"type": "speech.audio.done", "usage": {"input_tokens": 2, "output_tokens": 5, "total_tokens": 7}}


def transcript_events():
    return [
        event({"type": "transcript.text.delta", "delta": "Hello"}),
        event({"type": "transcript.text.delta", "delta": " there"}),
    ]


TRANSCRIPT_DONE = {"type": "transcript.text.done", "text": "Hello there",
                   "usage": {"type": "tokens", "input_tokens": 3, "output_tokens": 2, "total_tokens": 5}}


def image_event(kind, **extra):
    e = {"type": kind, "b64_json": "aW1hZ2U=", "created_at": 1700000000, "size": "1024x1024",
         "quality": "high", "background": "opaque", "output_format": "png"}
    e.update(extra)
    return e


IMAGE_USAGE = {"total_tokens": 100, "input_tokens": 50, "output_tokens": 50,
               "input_tokens_details": {"text_tokens": 10, "image_tokens": 40}}

STREAM_ERROR = {"type": "error", "error": {"message": "The server had an error.", "type": "server_error", "code": None}}


def multipart(content_type, body):
    """The parts of a multipart/form-data body: name -> bytes."""
    boundary = content_type.split("boundary=", 1)[1].strip('"').encode()
    parts = {}
    for chunk in body.split(b"--" + boundary)[1:]:
        if chunk.startswith(b"--"):
            break
        head, _, data = chunk[2:].partition(b"\r\n\r\n")
        name = head.split(b'name="', 1)[1].split(b'"', 1)[0].decode()
        parts[name] = data[:-2]
    return parts


def agent_session(status):
    return {"id": "sess_1", "object": "agent.session", "created_at": 1700000000, "last_active_at": 1700000060,
            "status": status, "required_actions": [], "error": None, "metadata": {}, "vault_ids": [],
            "spend_control": {"limit": None, "consumed": 3},
            "agent": {"id": "agent_1", "name": None, "model": "test", "reasoning": {"effort": "low", "summary": None},
                      "text": {"format": {"type": "text"}, "verbosity": "medium"}, "service_tier": "auto",
                      "instructions": None, "tools": [],
                      "multi_agent": {"enabled": False, "max_concurrent_subagents": None}},
            "environment": {"type": "none"},
            "usage": {"input_tokens": 3, "input_tokens_details": {"cached_tokens": 0}, "output_tokens": 2,
                      "output_tokens_details": {"reasoning_tokens": 0}, "total_tokens": 5}}


def agent_events():
    def delta(i, text):
        return event({"type": "agent.session.turn.output_text.delta", "event_id": "evt_%d" % i,
                      "session_id": "sess_1", "turn_id": "turn_1", "item_id": "msg_1", "output_index": 0,
                      "content_index": 0, "delta": text})
    return [event({"type": "agent.session.in_progress", "event_id": "evt_1", "session": agent_session("in_progress")}),
            delta(2, "Hello"), delta(3, " there")]


AGENT_IDLE = {"type": "agent.session.idle", "event_id": "evt_4", "session": agent_session("idle")}
AGENT_ERROR = {"type": "error", "event_id": "evt_4", "session_id": "sess_1",
               "error": {"type": "server_error", "code": None, "message": "The server had an error.", "param": None}}

uploads = {}
last_agent_stream = ["none"]
last_upload = [None]


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *a):
        pass

    def send_json(self, status, obj):
        body = json.dumps(obj).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def send_stream(self, parts):
        self.send_stream_head()
        data = "".join(parts).encode()
        for i in range(0, len(data), 5):
            self.wfile.write(data[i:i + 5])
            self.wfile.flush()
            time.sleep(0.001)
        self.close_connection = True

    def send_open_stream(self, parts):
        """parts, then more events for 5 seconds, unless the client closes
        the stream first."""
        last_agent_stream[0] = "pending"
        self.send_stream_head()
        try:
            self.wfile.write("".join(parts).encode())
            self.wfile.flush()
            for i in range(50):
                time.sleep(0.1)
                self.wfile.write(event(dict(AGENT_IDLE, event_id="evt_late_%d" % i)).encode())
                self.wfile.flush()
            last_agent_stream[0] = "sent to the end"
        except (BrokenPipeError, ConnectionResetError):
            last_agent_stream[0] = "closed by the client"
        self.close_connection = True

    def send_stream_head(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream; charset=utf-8")
        self.send_header("Connection", "close")
        self.end_headers()

    def do_GET(self):
        if self.path == "/v1/debug/last-agent-stream":
            # Once the stream is over, whoever ended it.
            for _ in range(100):
                if last_agent_stream[0] != "pending":
                    break
                time.sleep(0.1)
            body = last_agent_stream[0].encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            return self.wfile.write(body)
        if self.path == "/v1/debug/last-upload":
            body = (uploads[last_upload[0]]["status"] if last_upload[0] else "none").encode()
            self.send_response(200)
            self.send_header("Content-Type", "text/plain")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            return self.wfile.write(body)
        self.send_json(404, {"error": {"message": "unknown path " + self.path, "type": "invalid_request_error"}})

    def uploads(self, raw):
        path = self.path[len("/v1/uploads"):].strip("/").split("/")
        if path == [""]:
            req = json.loads(raw)
            uid = "upload_%d" % (len(uploads) + 1)
            uploads[uid] = dict(req, id=uid, object="upload", created_at=1700000000,
                                expires_at=1700003600, status="pending", parts={})
            last_upload[0] = uid
            return self.send_json(200, self.upload_object(uploads[uid]))
        up = uploads.get(path[0])
        if up is None:
            return self.send_json(404, {"error": {"message": "no such upload", "type": "invalid_request_error"}})
        if path[1:] == ["parts"]:
            data = multipart(self.headers["Content-Type"], raw)["data"]
            if up["filename"] == "bad.bin" and len(up["parts"]) == 1:
                return self.send_json(400, {"error": {"message": "This part is refused.", "type": "invalid_request_error"}})
            if sum(len(d) for d in up["parts"].values()) + len(data) > up["bytes"]:
                # As the API answers (seen on 2026-12-11).
                return self.send_json(400, {"error": {
                    "message": "Uploaded bytes will exceed the specified file size of %d." % up["bytes"],
                    "type": "invalid_request_error", "param": "uploaded_bytes",
                    "code": "uploaded_bytes_above_specified"}})
            pid = "part_%d" % (len(up["parts"]) + 1)
            up["parts"][pid] = data
            return self.send_json(200, {"id": pid, "object": "upload.part", "created_at": 1700000000, "upload_id": up["id"]})
        if path[1:] == ["complete"]:
            if up["filename"] == "unfinished.txt":
                return self.send_json(400, {"error": {"message": "This upload cannot be completed.", "type": "invalid_request_error"}})
            content = b"".join(up["parts"][i] for i in json.loads(raw)["part_ids"])
            if len(content) != up["bytes"]:
                return self.send_json(400, {"error": {"message": "%d bytes, not %d" % (len(content), up["bytes"]), "type": "invalid_request_error"}})
            up["status"] = "completed"
            up["file"] = {"id": "file-1", "object": "file", "bytes": len(content), "created_at": 1700000000,
                          "filename": up["filename"], "purpose": up["purpose"], "status": "processed",
                          "status_details": content.decode()}
            return self.send_json(200, self.upload_object(up))
        if path[1:] == ["cancel"]:
            up["status"] = "cancelled"
            return self.send_json(200, self.upload_object(up))
        self.send_json(404, {"error": {"message": "unknown path " + self.path, "type": "invalid_request_error"}})

    @staticmethod
    def upload_object(up):
        o = {k: up[k] for k in ("id", "object", "created_at", "expires_at", "filename", "bytes", "purpose", "status")}
        if "file" in up:
            o["file"] = up["file"]
        return o

    def do_POST(self):
        n = int(self.headers.get("Content-Length", "0"))
        raw = self.rfile.read(n)
        if self.headers.get("Authorization") != "Bearer test":
            return self.send_json(400, {"error": {"message": "not as expected: the key", "type": "invalid_request_error"}})
        if self.path.startswith("/v1/uploads"):
            return self.uploads(raw)
        ctype = self.headers.get("Content-Type", "")
        if ctype.startswith("multipart/form-data"):
            req = {k: v.decode(errors="replace") for k, v in multipart(ctype, raw).items()}
            req["stream"] = req.get("stream") == "true"
        else:
            req = json.loads(raw or b"{}")
        if self.path == "/v1/audio/speech":
            req["stream"] = req.get("stream_format") == "sse"
        model = req.get("agent_id") if self.path == "/v1/agents/sessions" else req.get("model")
        problem = None
        if model != "whole" and req.get("stream") is not True:
            problem = "stream: true"
        if problem:
            return self.send_json(400, {"error": {"message": "not as expected: " + problem, "type": "invalid_request_error"}})
        if self.path == "/v1/agents/sessions" and self.headers.get("OpenAI-Beta") != "agents=v1":
            # As the API answers (seen on 2026-12-11).
            return self.send_json(400, {"error": {
                "message": "To access the Agents API, set the 'OpenAI-Beta' header to 'agents=v1'.",
                "type": "invalid_beta", "param": None, "code": "invalid_beta"}})
        if model == "unavailable":
            return self.send_json(503, {"error": {"message": "The engine is currently overloaded.", "type": "server_error"}})
        if self.path == "/v1/chat/completions":
            if model == "whole":
                return self.send_json(200, chat_whole())
            parts = chat_stream()
            if model == "error":
                parts = parts[:2] + ["data: %s\n\n" % json.dumps({"error": {"message": "The server had an error.", "type": "server_error", "param": None, "code": None}})]
            elif model == "cut":
                parts = parts[:3]
            else:
                parts = parts + ["data: [DONE]\n\n"]
            return self.send_stream(parts)
        if self.path == "/v1/responses":
            if model == "whole":
                return self.send_json(200, response("completed", [MESSAGE]))
            parts = responses_start()
            if model == "error":
                parts = parts + [event({"type": "error", "code": "server_error", "message": "The server had an error.", "param": None, "sequence_number": 3})]
            elif model != "cut":
                parts = parts + [event({"type": "response.completed", "response": response("completed", [MESSAGE]), "sequence_number": 3})]
            return self.send_stream(parts)
        if self.path == "/v1/audio/speech":
            if model == "whole":
                body = b"Hello there"
                self.send_response(200)
                self.send_header("Content-Type", "audio/mpeg")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                return self.wfile.write(body)
            parts = self.ending(model, speech_events(), SPEECH_DONE)
            # The API ends speech with [DONE]: its decoder failed on it
            # before it took it (seen on 2026-12-11).
            if model == "stream":
                parts = parts + ["data: [DONE]\n\n"]
            return self.send_stream(parts)
        if self.path == "/v1/audio/transcriptions":
            if model == "whole":
                return self.send_json(200, {"text": "Hello there"})
            return self.send_stream(self.ending(model, transcript_events(), TRANSCRIPT_DONE))
        if self.path in ("/v1/images/generations", "/v1/images/edits"):
            kind = "image_generation" if self.path.endswith("generations") else "image_edit"
            if model == "whole":
                return self.send_json(200, {"created": 1700000000, "data": [{"b64_json": "aW1hZ2U="}], "usage": IMAGE_USAGE})
            partial = [event(image_event(kind + ".partial_image", partial_image_index=0))]
            return self.send_stream(self.ending(model, partial, image_event(kind + ".completed", usage=IMAGE_USAGE)))
        if self.path == "/v1/agents/sessions":
            if model == "whole":
                return self.send_json(201, agent_session("idle"))
            if model == "open":
                return self.send_open_stream(agent_events() + [event(AGENT_IDLE)])
            return self.send_stream(self.ending(model, agent_events(), AGENT_IDLE, error=AGENT_ERROR))
        self.send_json(404, {"error": {"message": "unknown path " + self.path, "type": "invalid_request_error"}})

    @staticmethod
    def ending(model, parts, last, error=STREAM_ERROR):
        if model == "error":
            return parts + [event(error)]
        if model == "cut":
            return parts
        return parts + [event(last)]


ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
