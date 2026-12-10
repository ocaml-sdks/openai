"""A stand-in for the OpenAI API's POST /v1/chat/completions and
POST /v1/responses, for checks/stream.

python3 server.py PORT. The request's model picks the answer:
  stream       a stream, sent 5 bytes at a time
  error        the start of a stream, then an error
  cut          a stream that ends early (before [DONE], or before
               response.completed)
  whole        the whole answer as JSON (a request without stream)
  unavailable  a 503 with an error body
Each answer is checked against the request: the key (Authorization:
Bearer test) and, but for whole, "stream": true. A mismatch is a 400 that
says what is wrong.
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
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream; charset=utf-8")
        self.send_header("Connection", "close")
        self.end_headers()
        data = "".join(parts).encode()
        for i in range(0, len(data), 5):
            self.wfile.write(data[i:i + 5])
            self.wfile.flush()
            time.sleep(0.001)
        self.close_connection = True

    def do_POST(self):
        n = int(self.headers.get("Content-Length", "0"))
        req = json.loads(self.rfile.read(n) or b"{}")
        model = req.get("model")
        problem = None
        if self.headers.get("Authorization") != "Bearer test":
            problem = "the key"
        elif model != "whole" and req.get("stream") is not True:
            problem = "stream: true"
        if problem:
            return self.send_json(400, {"error": {"message": "not as expected: " + problem, "type": "invalid_request_error"}})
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
        self.send_json(404, {"error": {"message": "unknown path " + self.path, "type": "invalid_request_error"}})


ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Handler).serve_forever()
