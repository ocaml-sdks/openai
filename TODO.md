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
- The streams of speech, transcriptions and images, and
  `upload_in_parts`, have met only `checks/stream`'s stand-in, which
  follows the specification and our reading of it. A live check would
  confirm the shape of an `error` event in the middle of a stream, the
  content type of streamed speech, what the API makes of each part's
  filename and content type, and whether a part sent twice, after a
  retry, is left out of the file when its id is not given to `complete`.
  `checks/live/media_check` does that, billed for a short speech, its
  transcription and an image; it has not been run yet.
- `upload_in_parts` sends the parts one after the other; the API takes
  them in parallel too, at the cost of holding several in memory.
