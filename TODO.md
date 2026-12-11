# To do

- `agent_session_stream` has met only the stand-in. A live check would
  show whether the API closes the stream when the session stops (the
  runners stop reading there either way), and what an `error` event in
  a session looks like. A session runs on OpenAI's hosts, so it may cost
  more than a few tokens: see the pricing first.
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
