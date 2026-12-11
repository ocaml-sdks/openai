# To do

- `checks/live/agent_check` passed on 2026-12-11: the API closes a
  session's stream as soon as the session is idle, and the idle
  session had no `usage` and 0 cents `consumed` (floored) for a
  one-line answer. Still unseen: an `error` event in a session.
- The Realtime API, over WebSocket, is out of reach of the runners: only
  its REST operations (client secrets, calls) are bound. Its client and
  server events, schemas of the specification, are not generated, since
  no operation refers to them; they could be, as GitHub's webhook events
  are. The `websocket` package could
  carry them: its core is a functor over cohttp's I/O, with
  `websocket-lwt-unix` for Lwt; JavaScript has its own WebSocket.
- An `error` event in the middle of a media stream has not been seen
  live: the decoders take one as the Responses API's, with its error in
  `error` or in its own members. `checks/live/media_check` passed on
  2026-12-11 (speech, its transcription, an image, uploads in parts);
  it also showed that files of purpose `assistants` cannot be
  downloaded, and that the API refuses a part beyond an upload's size.
- `upload_in_parts` sends the parts one after the other; the API takes
  them in parallel too, at the cost of holding several in memory.
