# To do

- `checks/live/agent_check` passed on 2026-12-11: the API closes a
  session's stream as soon as the session is idle, and the idle
  session had no `usage` and 0 cents `consumed` (floored) for a
  one-line answer. Still unseen: an `error` event in a session.
- The Realtime API over WebSocket: `checks/live/realtime_check` (Eio)
  passed on 2026-12-15 with gpt-realtime-mini: every event decoded, the
  text answer came in deltas, and the server closed the session after
  ours. Its usage said 0 input tokens for a response made from
  instructions alone. `realtime_check_lwt` and `realtime_check_js`
  (node) passed the same way on 2026-12-15. With an invalid key, all three
  reached the API and got the same `error` event, which shows that a
  wrong key opens a session rather than failing the handshake, and that
  the JavaScript transport's key in a subprotocol is read. Without a
  `close` of the client's, the server closed that session at once. In a
  browser, with an ephemeral key from `realtime_secret`,
  `checks/live/realtime_check_js.html` passed on 2026-12-15 the same
  way. The Eio and Lwt transports open their own TLS connections: they
  could move to openapi-gen's runners if another API needs WebSocket.
- GPT-Live: `Openai_live` and the `Live` modules of the Eio and Lwt
  transports. With an invalid key, `checks/live/live_check` got an HTTP
  401 at the handshake, unlike Realtime, which opens a session and sends
  an `error` event; the key in a subprotocol is not read, so the
  JavaScript transport does not open Live sessions. `live_check` passed
  on 2026-12-15 with gpt-live-1.1: session.started, one other known
  event, then session.closed (close_requested, 0 seconds of usage) after
  our session.close, and the end of the session; whether the server sent
  a WebSocket close or dropped the connection, the check does not say.
  `live_check --sideband --fork` passed on 2026-12-15: the sideband
  attached and replayed session.started, the fork of the stored session
  started and closed. After session.closed the server drops the
  session's and the fork's connections without a close frame; it
  answers the sideband's close with code 1000.
- The Responses API over WebSocket (`Openai_responses_ws`): with an
  invalid key, the server refuses the handshake with a 401, as Live
  does, and reads no key in a subprotocol, so the JavaScript transport
  does not open it. `checks/live/responses_ws_check` passed on
  2026-12-15 with gpt-6.3-astra, both turns. With gpt-4.1-mini, the first
  turn worked, and the second, which follows it with
  previous_response_id and store set to false, got an error event, "The
  selected model is not supported for this request"; OpenAI's guide
  names no such limit. Steering (`response.steer`) has not been tried. Audio has not been sent: `session.input_audio.append` takes
  it in base64, in the format that `session.start` set, such as raw
  mono 16-bit little-endian PCM.
- An `error` event in the middle of a media stream has not been seen
  live: the decoders take one as the Responses API's, with its error in
  `error` or in its own members. `checks/live/media_check` passed on
  2026-12-11 (speech, its transcription, an image, uploads in parts);
  it also showed that files of purpose `assistants` cannot be
  downloaded, and that the API refuses a part beyond an upload's size.
- `upload_in_parts` sends the parts one after the other; the API takes
  them in parallel too, at the cost of holding several in memory.
