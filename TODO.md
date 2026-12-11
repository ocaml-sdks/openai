# To do

- The streams of `A.Assistants` and `A.Agents` are typed, but nothing
  rebuilds what they make, as `Openai_stream` does for responses, chat
  completions, speech, transcriptions and images; a runner's
  `stream_with` can be given a decoder for them. Check first whether the
  Assistants API still runs: the specification marks some of its
  operations deprecated.
- The Realtime API, over WebSocket, is out of reach of the runners: only
  its REST operations (client secrets, calls) are bound. Its client and
  server events, schemas of the specification, are not generated, since
  no operation refers to them; they could be, as GitHub's webhook events
  are. The `websocket` package could
  carry them: its core is a functor over cohttp's I/O, with
  `websocket-lwt-unix` for Lwt; JavaScript has its own WebSocket.
- `checks/live/media_check`, run on 2026-12-11 before the fixes that
  followed, failed on speech (an event that was not an object: probably
  a final `data: [DONE]`, which the decoders now accept) and on the image
  model, which the account did not have (it now picks one the account
  lists). Run it again to see speech, transcriptions and images live. It
  showed that uploads in parts work, that files of purpose `assistants`
  cannot be downloaded, and that the API refuses a part beyond the
  upload's size. Still unseen: an `error` event in the middle of a
  stream.
- `upload_in_parts` sends the parts one after the other; the API takes
  them in parallel too, at the cost of holding several in memory.
