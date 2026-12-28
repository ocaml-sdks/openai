# OCaml bindings for the OpenAI API

This repository lets you use OpenAI's API from OCaml:

- **Every operation**, in modules such as `Openai_api.Responses`,
  `Openai_api.Chat`, `Openai_api.Files` and `Openai_api.Models`, and the
  administration API (`Openai_api.Organization`, `Openai_api.Projects`),
  generated from OpenAI's OpenAPI specification with its documentation.
- **Streamed answers**: the events or chunks of responses, chat
  completions, speech, transcriptions, images and agent sessions as they
  come, and what they make.
- **Large files**, uploaded in parts.
- **Sessions over WebSocket**: the Realtime API, the Live API
  (GPT-Live), and responses, many on one connection.

One client sends them, with Lwt, Eio or Async, natively or, with Lwt, in
JavaScript and WebAssembly. It retries failed requests as OpenAI's own
SDKs do, and waits up to 10 minutes for an answer.

The generator, the runtime and the runners are a separate project,
[openapi-gen](https://github.com/ocaml-sdks/openapi-gen).

## Getting started

The packages are not released yet. Pin them from this repository, from
openapi-gen, and from navette, whose httpc sends the requests:

<!-- $MDX skip -->
```sh
for p in navette-kit navette-wire navette-httpc navette-httpd navette-ws navette-lwt navette-eio navette-async; do
  opam pin add -n $p.0.1 git+https://github.com/ocaml-sdks/navette.git
done
opam pin add -n git+https://github.com/ocaml-sdks/openapi-gen.git
opam pin add -n git+https://github.com/ocaml-sdks/openai.git
opam install openai-api-lwt
```

### A first response

This program asks a model a question and prints the answer. Its `dune`
file:

<!-- $MDX skip -->
```dune
(executable
 (name main)
 (libraries openai-api openai-api-lwt lwt.unix))
```

and `main.ml`:

```ocaml
module A = Openai_api

(* The text of a response: that of its messages. *)
let text (r : A.Responses.Response.t) =
  String.concat ""
    (List.concat_map
       (fun (item : A.Responses.Output_item.t) ->
         match item.type_ with
         | Message m ->
             List.filter_map
               (function { A.Responses.Output_message_content.type_ = Output_text t } -> Some t.text | _ -> None)
               m.content
         | _ -> [])
       r.output)

let () =
  let client = Openai_lwt.Client.from_env () in
  let op =
    A.Responses.create
      ~body:(A.Responses.Create_response.make ~model:(String "gpt-6.2-astra") ~input:(Text_input "Why is the sky blue? Two sentences.") ())
      ()
  in
  print_endline (text (Lwt_main.run (Openai_lwt.run client op)))
```

`A.Responses.create` describes the request, and `Openai_lwt.run` sends
it and decodes the answer, an `A.Responses.Response.t`. Its `output` is
a list of items: messages, but also reasoning or a call to one of your
tools, each a case of `A.Responses.Output_item.t`.

`Client.from_env` reads your key in `OPENAI_API_KEY`. Set
`OPENAI_LOG=debug` to see each request on stderr, without the key.
`OPENAI_LOG=trace` also prints the bodies of requests and responses, the
first 4 KB of each. They hold whatever the API exchanges, secrets
included, so use `trace` to debug, not in logs that others read.

### Streaming the answer

A long answer takes a while. Ask for it as a stream, with `~stream:true`,
and `Openai_lwt.responses_stream` gives each event as it comes: here,
the text, printed piece by piece. It returns the whole response once the
stream ends, as `run` would have:

```ocaml
let ask client question =
  let print (e : A.Responses.Response_stream_event.t) =
    (match e.type_ with Response_output_text_delta d -> print_string d.delta | _ -> ());
    Lwt.return_unit
  in
  let op =
    A.Responses.create
      ~body:(A.Responses.Create_response.make ~model:(String "gpt-6.2-astra") ~input:(Text_input question) ~stream:true ())
      ()
  in
  Openai_lwt.responses_stream ~on_event:print client op
```

If the API reports an error in the middle of the stream, or the response
fails, the promise fails with that error. A response cut short, by
`max_output_tokens` for instance, ends with the status `incomplete`.

### Chat completions

The Chat Completions API, in `A.Chat`, works the same way.
`Openai_lwt.chat_stream` gives each chunk as it comes and returns the
whole chat completion, with the pieces of each message and of its tool
calls put together:

```ocaml
let chat client question =
  let user = A.Chat.Chat_completion_request_user_message.make ~content:(Text_content question) () in
  let op =
    A.Chat.create_completion
      ~body:
        (A.Chat.Create_chat_completion_request.make ~model:"gpt-6.2-astra" ~stream:true
           ~messages:[ A.Chat.Chat_completion_request_message.make ~role:(User user) () ]
           ())
      ()
  in
  let print (c : A.Chat.Create_chat_completion_stream_response.t) =
    List.iter
      (fun (ch : A.Chat.Create_chat_completion_stream_response_choices_item.t) -> Option.iter print_string ch.delta.content)
      c.choices;
    Lwt.return_unit
  in
  Openai_lwt.chat_stream ~on_chunk:print client op
```

A stream gives the number of tokens used only when asked, with
`~stream_options` and `include_usage`.

### Speech, transcriptions and images

The audio and image APIs stream too. `Openai_lwt.transcription_stream`
gives the pieces of text as they are transcribed, and returns the whole
transcription:

```ocaml
let transcribe client ~filename audio =
  let print (e : A.Audio.Create_transcription_response_stream_event.t) =
    (match e.type_ with Transcript_text_delta d -> print_string d.delta | _ -> ());
    Lwt.return_unit
  in
  let file = Openapi_runtime.Multipart.file ~filename ~content_type:"audio/wav" audio in
  let op =
    A.Audio.create_transcription
      ~body:(A.Audio.Create_transcription_body.make ~file ~model:"gpt-transcribe" ~stream:true ())
      ()
  in
  Openai_lwt.transcription_stream ~on_event:print client op
```

`Openai_lwt.speech_stream` returns the audio of speech asked for with
`~stream_format:Sse`, and `image_stream` and `image_edit_stream` the
images of a request with `~stream:true`; their events come as they
do, the partial images included.

### Agent sessions

A session of a managed agent streams its work as it goes.
`Openai_lwt.agent_session_stream` gives its events, here to print its
text, and returns the session once it stops working: idle, waiting for
actions such as tool results, at its spending limit, or failed. The
session's `status` says which, and its `required_actions` what it waits
for:

```ocaml
let ask_agent client ~agent_id question =
  let print (e : A.Agents.Session_event.t) =
    (match e.type_ with Agent_session_turn_output_text_delta d -> print_string d.delta | _ -> ());
    Lwt.return_unit
  in
  let op =
    A.Agents.create_session
      ~body:
        (A.Agents.Create_agent_session_params.make
           ~environment:(A.Agents.Environment_param.make ~type_:None ())
           ~agent_id ~input:(String question) ~stream:true ())
      ()
  in
  Openai_lwt.agent_session_stream ~on_event:print client op
```

A session with no environment (`~type_:None`) runs no hosted sandbox,
and is billed for its model's tokens. `~spend_control` sets a limit, in
US cents, at which the session pauses
(`A.Agents.Session_budget_control_params.make ~limit:5L ()`).

### Large files

A large file can go in parts, with the Uploads API: up to 64 MB a part,
and 8 GB in all.
`Openai_lwt.upload_in_parts` creates the upload, sends the parts one
after the other, reading each when it is needed, and completes the
upload, whose `file` is then ready. If a part fails, the upload is
cancelled:

```ocaml
let upload_file client path =
  let open Lwt.Syntax in
  Lwt_io.with_file ~mode:Input path (fun ic ->
      let* bytes = Lwt_io.length ic in
      let request =
        A.Uploads.Create_upload_request.make ~filename:(Filename.basename path) ~purpose:Batch
          ~bytes:(Int64.to_int bytes) ~mime_type:"application/jsonl" ()
      in
      let read n =
        let buf = Bytes.create n in
        let+ () = Lwt_io.read_into_exactly ic buf 0 n in
        Bytes.unsafe_to_string buf
      in
      let+ (upload : A.Uploads.Upload.t) = Openai_lwt.upload_in_parts client request read in
      Option.map (fun (f : A.Files.Open_ai_file.t) -> f.id) upload.file)
```

### Errors, retries and timeouts

A failure raises `Openai_lwt.Error`, whose argument says what went
wrong: `Status` for an error the API answered, with its type, such as
`invalid_request_error`, and its message; `Rate_limited` for a rate limit
once retries are spent; `Transport` when no answer came.
`Openapi_runner.pp_error` prints them:

```ocaml
let model_owner client id =
  Lwt.catch
    (fun () -> Lwt.map (fun (m : A.Models.Model.t) -> m.owned_by) (Openai_lwt.run client (A.Models.retrieve ~model:id ())))
    (function
      | Openai_lwt.Error e -> Lwt.return (Format.asprintf "%s: %a" id Openapi_runner.pp_error e)
      | e -> Lwt.fail e)
```

Requests are retried after a network error, a 408, a 409, a 429 or a
5xx, as OpenAI's SDKs do, unless the API's `x-should-retry` header says
not to. Each attempt may take 10 minutes; `Client.make ~timeout`
changes that, and `Client.with_ ~timeout` gives a copy of a client
another timeout for some calls. A stream's timeout is the longest
wait for its next piece, and `~deadline` limits the whole call.

### Lists, organizations and projects

The operations that list things, such as `A.Files.list`, return a page
at a time. `Openai_lwt.all` follows the pages, and `Openai_lwt.items`
gives the items as a lazy sequence:

```ocaml
let files client =
  Lwt.map (List.map (fun (f : A.Files.Open_ai_file.t) -> f.filename)) (Openai_lwt.all client (A.Files.list ()))
```

The administration API, in `A.Organization`, `A.Projects`, `A.Usage`
and their neighbours, needs an admin key in `OPENAI_API_KEY`. A key
used with several organizations or projects says which with the
`OpenAI-Organization` and `OpenAI-Project` headers, which
`Client.make ~headers` sends with every request.

### Webhooks

A project's webhooks get OpenAI's events, such as a batch completed or a
background response done, as `POST` requests to your server.
`openai-api.webhooks` checks and decodes them. Each request is signed
with the webhook's signing secret, `whsec_...`, which the dashboard shows
when the webhook is made. `Openai_webhooks.receive` checks the signature
against the body as received, refuses a delivery sent more than five
minutes away from now, and decodes the event:

```ocaml
let handle ~secret ~headers body =
  match Openai_webhooks.receive ~now:(Unix.gettimeofday ()) ~secret ~headers body with
  | Error e ->
      Format.eprintf "%a@." Openai_webhooks.pp_error e;
      400
  | Ok { event = `Response_completed e; _ } ->
      Printf.printf "response %s completed\n" e.data.id;
      200
  | Ok { event; _ } ->
      Printf.printf "%s\n" (Openai_webhooks.Event.type_ event);
      200
```

Each case of `Openai_webhooks.Event.t` holds the whole event, generated
from the specification; a type of event added since is `` `Other ``,
with its JSON. OpenAI delivers an event again until it gets a 2xx, with
the same `id`.

### With Eio or Async

`openai-api-eio` and `openai-api-async` have the same functions, in
`Openai_eio` and `Openai_async`. With Eio, a client needs a switch,
which holds its connections, the network and a clock:

```ocaml
let eio_models () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let conn = Openapi_eio.make ~sw ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env) () in
  let client = Openai_eio.Client.from_env conn in
  let models = Openai_eio.run client (A.Models.list ()) in
  List.iter (fun (m : A.Models.Model.t) -> print_endline m.id) models.data
```

### The Realtime API

The Realtime API holds a conversation over a WebSocket connection: the
client sends events, and the server answers with others as they come.
`openai-api-websocket-eio` opens such a session with Eio, with the key
and base URL of an `Openai_eio` client. A voice application sends audio
in `input_audio_buffer.append` events from one fiber, and plays the
audio deltas that another receives. Here, a text answer:

```ocaml
let realtime_hello () =
  Eio_main.run @@ fun env ->
  let net = Eio.Stdenv.net env in
  Eio.Switch.run @@ fun sw ->
  let client = Openai_eio.Client.from_env (Openapi_eio.make ~sw ~net ~clock:(Eio.Stdenv.clock env) ()) in
  let session = Openai_websocket_eio.connect ~sw ~net ~clock:(Eio.Stdenv.clock env) client ~model:"gpt-realtime-mini" in
  Openai_websocket_eio.send session
    (Response_create
       (A.Realtime.Realtime_client_event_response_create.make
          ~response:
            (A.Realtime.Realtime_response_create_params.make ~output_modalities:[ Text ]
               ~instructions:"Say hello in five words." ())
          ()));
  let rec read () =
    match Openai_websocket_eio.receive session with
    | Some (Response_output_text_delta d) -> print_string d.delta; read ()
    | Some (Response_done _) -> print_newline (); Openai_websocket_eio.close session
    | Some (Error e) -> prerr_endline e.error.message; Openai_websocket_eio.close session
    | Some _ -> read ()
    | None -> ()
  in
  read ()
```

An `error` event reports a problem, the client's or the server's; most
leave the session open. Events that these bindings do not know yet
come as `Other`, with their JSON.

`openai-api-websocket-lwt` has the same functions for Lwt on Unix, with
the key and base URL of an `Openai_lwt` client:

```ocaml
let realtime_lwt_hello () =
  let open Lwt.Syntax in
  Lwt_main.run
    (let* session = Openai_websocket_lwt.connect (Openai_lwt.Client.from_env ()) ~model:"gpt-realtime-mini" in
     let* () =
       Openai_websocket_lwt.send session
         (Response_create
            (A.Realtime.Realtime_client_event_response_create.make
               ~response:
                 (A.Realtime.Realtime_response_create_params.make ~output_modalities:[ Text ]
                    ~instructions:"Say hello in five words." ())
               ()))
     in
     let rec read () =
       let* e = Openai_websocket_lwt.receive session in
       match e with
       | Some (Response_output_text_delta d) -> print_string d.delta; read ()
       | Some (Response_done _) -> print_newline (); Openai_websocket_lwt.close session
       | Some (Error e) -> prerr_endline e.error.message; Openai_websocket_lwt.close session
       | Some _ -> read ()
       | None -> Lwt.return ()
     in
     read ())
```

`openai-api-websocket-js` has them too, for programs compiled with
js_of_ocaml or wasm_of_ocaml, in browsers and in node 22 and later. It
uses the environment's `WebSocket`, which cannot send headers, so the
key goes in a subprotocol instead. A web page shows its key to whoever
uses it: give it an ephemeral key, which your server asks for with
`A.Realtime.create_client_secret` and which expires after 10 minutes by
default.

### The Live API

The Live API (GPT-Live, in alpha) holds a voice conversation over a
WebSocket too, with events of its own. `Openai_websocket_eio.Live` and
`Openai_websocket_lwt.Live` open its sessions, and the same `send`,
`receive` and `close` carry them. The first event gives the model; to
end a session, send `session.close`, and read until `session.closed`,
which gives the session's usage:

```ocaml
let live_session () =
  let open Lwt.Syntax in
  Lwt_main.run
    (let* session = Openai_websocket_lwt.Live.connect (Openai_lwt.Client.from_env ()) in
     let* () =
       Openai_websocket_lwt.send session
         (Session_start
            (A.Live.Live_session_start_event.make
               ~session:(A.Live.Live_session_create_params.make ~model:"gpt-live-1.1" ())
               ()))
     in
     let rec read () =
       let* e = Openai_websocket_lwt.receive session in
       match e with
       | Some (Session_started _) ->
           (* Send audio in session.input_audio.append events, play the
              session.output_audio.delta events; here, end at once. *)
           let* () = Openai_websocket_lwt.send session (Session_close (A.Live.Live_session_close_param.make ())) in
           read ()
       | Some (Session_closed e) -> Printf.printf "%d seconds\n" e.usage.seconds; read ()
       | Some _ -> read ()
       | None -> Openai_websocket_lwt.close session
     in
     read ())
```

A session also has a sideband, which a server attaches to it to watch
and steer it (`Live.attach`), and a stored session can be forked
(`Live.fork`). A browser cannot open these WebSockets: Live reads the
key in a header only, and OpenAI points browsers to WebRTC
(`A.Live.create`).

### Responses over WebSocket

The Responses API also takes one WebSocket for many responses, which
saves a connection per turn: `Openai_websocket_eio.Responses` and
`Openai_websocket_lwt.Responses` open it, each
`response.create` event starts a response, with the body of
`Responses.create`, and its events come as over HTTP with
`stream: true`, each with the lane (`stream_id`) that its
`response.create` named. A turn that follows sends its
`previous_response_id` and its new input only:

```ocaml
let responses_over_websocket () =
  let open Lwt.Syntax in
  Lwt_main.run
    (let* ws = Openai_websocket_lwt.Responses.connect (Openai_lwt.Client.from_env ()) in
     let ask ?previous_response_id text =
       let* () =
         Openai_websocket_lwt.send ws
           (Response_create
              (A.Responses.Responses_client_event_response_create.make ?previous_response_id
                 ~model:(String "gpt-6.3-astra") ~input:(Text_input text) ()))
       in
       let rec read () =
         let* e = Openai_websocket_lwt.receive ws in
         match e with
         | Some { event = Stream (Response_output_text_delta d); _ } -> print_string d.delta; read ()
         | Some { event = Stream (Response_completed c); _ } -> print_newline (); Lwt.return c.response.id
         | Some { event = Error e; _ } -> Lwt.fail_with e.error.message
         | Some _ -> read ()
         | None -> Lwt.fail_with "closed"
       in
       read ()
     in
     let* id = ask "Name three colours." in
     let* _ = ask ~previous_response_id:id "The same, in French." in
     Openai_websocket_lwt.close ws)
```

An `error` event reports a request's error, such as a
`previous_response_id` that the connection does not know, and the
connection goes on. OpenAI ends a connection after 60 minutes.

## The packages

| Package | What it has |
|---|---|
| `openai-api` | The operations and their types, with no I/O; `openai-api.stream`, which rebuilds a response, a chat completion, speech, a transcription or images from its stream; `openai-api.realtime`, `openai-api.live` and `openai-api.responses-ws`, the events of Realtime and Live sessions and of responses over WebSocket; `openai-api.webhooks`, webhooks' signatures and events |
| `openai-api-lwt` | The runner for Lwt. Natively, it sends the requests with httpc; link `openapi-lwt-js` in JavaScript |
| `openai-api-eio` | The runner for Eio (OCaml 5.1 or later) |
| `openai-api-async` | The runner for Async (OCaml 5.1 or later) |
| `openai-api-websocket-eio` | A Realtime or Live session, or responses, over WebSocket, with Eio (OCaml 5.1 or later) |
| `openai-api-websocket-lwt` | A Realtime or Live session, or responses, over WebSocket, with Lwt on Unix |
| `openai-api-websocket-js` | A Realtime session over the WebSocket of a browser or of node, with js_of_ocaml or wasm_of_ocaml |

## Working on the bindings

`api/` is generated, and committed so that building the packages needs
neither the specification nor the generator:

- `gen/gen-api.sh` regenerates it from `gen/spec/openai.json`, with the
  front end `gen/src/openai_gen.ml`, which holds what the specification
  does not say: the names of the operations whose identifiers run their
  words together, the shapes of the lists' pages, the events of streams,
  the retries and the timeout.
- `gen/update-spec.sh` fetches the latest specification, which OpenAI
  publishes in [openai/openai-openapi](https://github.com/openai/openai-openapi),
  regenerates `api/` and lists what changed. A weekly workflow runs it
  and opens a pull request when something changed.

Development uses a checkout of openapi-gen, linked as `openapi-gen`:

<!-- $MDX skip -->
```sh
git clone https://github.com/ocaml-sdks/openapi-gen.git ../openapi-gen
ln -s ../openapi-gen openapi-gen
dune build
dune test
```

The checks:

- `checks/stream/run.sh` streams chat completions, responses, speech,
  transcriptions, images and agent sessions, and uploads files in parts,
  through the
  three runners from a local stand-in for the API, with no key and no
  network.
- `checks/live/models_check.exe` lists the models and the files, which
  is not billed.
- `checks/live/stream_check.exe` streams two short answers, a chat
  completion and a response, which costs a few hundred tokens of the
  model in `OPENAI_CHECK_MODEL`.
- `checks/live/media_check.exe` streams a short speech, its
  transcription and a low-quality image, and uploads two small files in
  parts, which it then deletes. It is billed for the speech, the
  transcription and the image; its first comment names the models and
  the variables that change them.
- `checks/live/agent_check.exe` streams two short agent sessions, with
  no environment and a limit of 5 cents each, and deletes them. It is
  billed for their tokens; its first comment says how the model is
  chosen.
- `checks/live/realtime_check.exe` (Eio), `realtime_check_lwt.exe` and
  `realtime_check_js.bc.js` (under node) open a Realtime session and ask
  for a text answer of at most 50 tokens, from the model given as their
  argument, `gpt-realtime-mini` by default. Each is billed a few hundred
  tokens.
  `checks/live/realtime_check_js.html` runs the last one in a browser,
  with an ephemeral key that `checks/live/realtime_secret.exe` makes;
  its first comment says how.
- `checks/live/live_check.exe` starts a Live session and closes it at
  once, with the model given as its argument, `gpt-live-1.1` by default;
  `--sideband` attaches a sideband to it, and `--fork` stores it and
  forks it. It is billed for the sessions' few seconds.
- `checks/live/responses_ws_check.exe` asks for two short answers over
  one WebSocket, the second following the first, with the model in
  `OPENAI_CHECK_MODEL`, `gpt-6.3-astra` by default. It is billed a few
  hundred tokens.

## License

ISC, for the code of this repository. OpenAI's specification, in
`gen/spec/`, is Copyright OpenAI, under the MIT License; see
[gen/spec/README.md](gen/spec/README.md).
