# To do

- `checks/live/agent_check` passed on 2026-12-11: the API closes a
  session's stream as soon as the session is idle, and the idle
  session had no `usage` and 0 cents `consumed` (floored) for a
  one-line answer. Still unseen: an `error` event in a session.
- The Realtime API over WebSocket has an Eio transport only
  (`openai-api-realtime-eio`). `checks/live/realtime_check` passed on
  2026-12-15 with gpt-realtime-mini: every event decoded, the text
  answer came in deltas, and the server closed the session after ours.
  Its usage said 0 input tokens for a response made from instructions
  alone. Next: Lwt, with
  `websocket-lwt-unix` (TLS through conduit, which needs `tls-lwt` or
  `lwt_ssl`), and JavaScript, with the platform's `WebSocket` and an
  ephemeral key sent as a subprotocol, since a browser cannot send
  headers. The Eio transport opens its own TLS connection: it could move
  to openapi-eio if another API needs WebSocket. GPT-Live
  (`/v1/live/sessions`, `LiveClientEvent` and `LiveServerEvent`) is a
  WebSocket API too, not bound.
- An `error` event in the middle of a media stream has not been seen
  live: the decoders take one as the Responses API's, with its error in
  `error` or in its own members. `checks/live/media_check` passed on
  2026-12-11 (speech, its transcription, an image, uploads in parts);
  it also showed that files of purpose `assistants` cannot be
  downloaded, and that the API refuses a part beyond an upload's size.
- `upload_in_parts` sends the parts one after the other; the API takes
  them in parallel too, at the cost of holding several in memory.
