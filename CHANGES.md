# Changes

## Unreleased

The first version.

- `openai-api`: every operation of the OpenAI API, generated from
  OpenAI's OpenAPI specification with its documentation, one module per
  group (`Openai_api.Responses`, `Openai_api.Chat`, `Openai_api.Files`,
  ...), with a type and a jsont codec for each schema, and the events of
  streams. Lists come a page at a time, in the four ways the API pages
  them. Operations whose identifiers run their words together get names
  from their path (`Organization.list_external_keys`). The Assistants
  API (assistants, threads and runs), which OpenAI shut down on
  2026-08-26, is left out, though the specification still has it.
- `openai-api.realtime`, `Openai_realtime`: the events of a Realtime
  session, generated from the specification's `RealtimeClientEvent` and
  `RealtimeServerEvent`, to and from the text of WebSocket messages, and
  the URL and headers that open a session.
- `openai-api-websocket-eio`, `Openai_websocket_eio`: a Realtime session
  over WebSocket with Eio, with navette's WebSocket client over a
  connection of httpc, and the key and base URL of an `Openai_eio` client.
  It answers pings, puts together messages sent in several frames, and
  reports a refused session as the API's error.
- `openai-api-websocket-lwt`, `Openai_websocket_lwt`: the same session
  with Lwt on Unix, with the key and base URL of an `Openai_lwt` client.
- `openai-api-websocket-js`, `Openai_websocket_js`: a Realtime session,
  as above, for js_of_ocaml and wasm_of_ocaml, with the `WebSocket` of a
  browser or of node, the key sent as a subprotocol, as OpenAI asks of
  browsers, which should be given an ephemeral key.
- `openai-api.live`, `Openai_live`: the events of a Live session
  (GPT-Live, in alpha), of the sideband attached to one, and of the fork
  of a stored one, generated from the specification's `LiveClientEvent`,
  `LiveServerEvent` and their sideband and fork versions, to and from
  the text of WebSocket messages, and the URLs of the three WebSockets.
  The transports of `openai-api-websocket-eio` and
  `openai-api-websocket-lwt` open them (`Live.connect`, `Live.attach`,
  `Live.fork`), with the same `send`, `receive` and `close`; after
  `session.closed`, a connection that ends without a WebSocket close
  ends the session as a close does.
- `openai-api.responses-ws`, `Openai_responses_ws`: the Responses API
  over WebSocket: the client's `response.create` and `response.steer`
  events, and the server's, which are the events of a response's
  stream, as over HTTP, with their lane (`stream_id`), the WebSocket's
  `error` event and the steering events. The transports of
  `openai-api-websocket-eio` and `openai-api-websocket-lwt` open it
  (`Responses.connect`), and give the code of the server's close frame
  (`close_code`).
- `openai-api.stream`, `Openai_stream`: decoders that rebuild a chat
  completion from its chunks, tool calls included, and give the response
  that ends a Responses stream; the audio of streamed speech, the
  transcription of a streamed transcription, the images of streamed
  image generations and edits, and the session that a streamed agent
  session ends with.
- `openai-api.webhooks`, `Openai_webhooks`: webhooks' signatures,
  checked as Standard Webhooks says, with a previous secret while a new
  one replaces it, and their events, a variant generated from the
  specification's webhooks.
- `openai-api-lwt`, `openai-api-eio` and `openai-api-async`: the runners
  with the API's base URL, the key in `OPENAI_API_KEY`, retries as
  OpenAI's own SDKs make them (408, 409, 429 and 5xx, whatever the
  method, unless `x-should-retry` says otherwise) and a timeout of 10
  minutes; and `chat_stream`, `responses_stream` and
  `beta_responses_stream`, `speech_stream`, `transcription_stream`,
  `image_stream`, `image_edit_stream` and `agent_session_stream`, which
  give a stream's chunks or events as they come and what they make,
  with an optional `~deadline`;
  and `upload_in_parts`, which uploads a large file in parts, read as
  they are sent, and cancels the upload if one fails.
- A codec is built when it is first used, so that a program in
  JavaScript or WebAssembly links only the codecs that it uses.
- The runners send their requests with httpc (ocaml-sdks/navette), which
  is openapi-gen's default: a native program needs no backend of its own.
  With Eio, `Openapi_eio.make` takes a switch, which holds the
  connections.
  Plain http only goes to this machine and its local link, unless the
  client is made with `~allow_http:true`, as for a mock server on
  another host.
- `gen/update-spec.sh` and a weekly workflow, which follow the
  specification and open a pull request when it changes.
