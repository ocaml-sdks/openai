# To do

- `checks/live/stream_check` has not been run yet: it is billed.
  `models_check` passed on 2026-12-11 (91 models, the files' pages, a
  404 decoded), but the account had no files, so it saw no page after
  the first.
- The streamed answers of the other APIs are typed (the events of
  `A.Audio`, `A.Images`, `A.Assistants` and `A.Agents`), but nothing
  rebuilds what they make, as `Openai_stream` does for responses and chat
  completions. A runner's `stream_with` can be given a decoder for them.
- The Realtime API, over WebSocket, is out of reach of the runners: only
  its REST operations (client secrets, calls) are bound.
- Uploads in parts (`A.Uploads`) work, one request at a time; there is no
  helper that splits a large file.
