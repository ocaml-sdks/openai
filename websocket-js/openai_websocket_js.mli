(** A Realtime session over the WebSocket of a JavaScript environment, for
    programs compiled with js_of_ocaml or wasm_of_ocaml: in browsers, and
    in node 22 and later.

    It works as [Openai_websocket_lwt] does: {!connect} opens a session
    with a model, {!send} sends the client's events, and {!receive} gives
    the server's. The environment's [WebSocket] does the rest: the
    connection, its TLS, and the answers to the server's pings.

    A WebSocket in JavaScript cannot send headers, so the key goes in a
    subprotocol, [openai-insecure-api-key.KEY], as OpenAI asks. A page
    shows its key to whoever uses it: in a browser, use an ephemeral key,
    which a server of yours asks for with [Realtime.create_client_secret]
    and which expires after 10 minutes by default, never the API key
    itself.

    {[
      let hello ~ephemeral_key =
        let open Lwt.Syntax in
        let client = Openai_lwt.Client.make (Openapi_runner.Token ephemeral_key) in
        let* s = Openai_websocket_js.connect client ~model:"gpt-realtime" in
        let* () =
          Openai_websocket_js.send s
            (Response_create
               (Openai_api.Realtime.Realtime_client_event_response_create.make ()))
        in
        let rec loop () =
          let* e = Openai_websocket_js.receive s in
          match e with
          | Some (Response_done _) | None -> Openai_websocket_js.close s
          | Some (Response_output_text_delta d) -> print_string d.delta; loop ()
          | Some _ -> loop ()
        in
        loop ()
    ]} *)

type t
(** A session: a WebSocket connection. *)

val connect : Openai_lwt.Client.t -> model:string -> t Lwt.t
(** [connect client ~model] opens a session with the model [model], with
    the key and base URL of [client] ({!Openai_realtime.url}): the token
    of [Openapi_runner.Token], or the bearer token of an [Authorization]
    header. The client's other headers, its [User-Agent] among them, are
    not sent, nor do its retries apply. Fails with [Openapi_runner.Error]
    as a [Transport] error when the connection fails, or when the
    environment has no [WebSocket]. OpenAI opens a session even for a
    wrong key: its first event is then an [error] event, after which it
    closes the session. *)

val send : t -> Openai_realtime.client_event -> unit Lwt.t
(** [send s e] sends the event [e]. Fails with [Openapi_runner.Error] as a
    [Transport] error when the session is closed. *)

val receive : t -> Openai_realtime.server_event option Lwt.t
(** [receive s] is the next event from the server, or [None] once the
    session is closed. Only one [receive] may wait at a time. An [error]
    event reports a problem of the client's or the server's; most leave
    the session open. Fails with [Openapi_runner.Error]: as an
    [Unexpected] error for a message that is not an event
    ({!Openai_realtime.decode}), after which the session goes on; as a
    [Transport] error when the connection ends before either side closed
    the session. *)

val close : t -> unit Lwt.t
(** [close s] closes the session: the server then closes the connection,
    and {!receive} gives [None]. *)
