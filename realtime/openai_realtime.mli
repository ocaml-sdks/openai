(** The Realtime API's events, without I/O.

    A Realtime session is a WebSocket connection: the client sends events,
    such as [session.update] or [response.create], and the server sends
    others, such as [session.created] or [response.output_text.delta],
    each as a text message holding a JSON object. This module gives the
    URL to connect to, the headers of the request that opens the
    connection, and each event to and from its text. A transport sends
    them: [Openai_websocket_eio], [Openai_websocket_lwt] or
    [Openai_websocket_js]. *)

type client_event = Openai_api.Realtime.Realtime_client_event.case
(** An event that the client sends. *)

type server_event = Openai_api.Realtime.Realtime_server_event.case
(** An event that the server sends. Those that were not known when these
    bindings were generated are [Other]. *)

val url : ?base_url:string -> model:string -> unit -> string
(** [url ~model ()] is the URL of a session with the model [model], such as
    [wss://api.openai.com/v1/realtime?model=gpt-realtime]. [base_url] is
    the API's base URL, by default [https://api.openai.com/v1]: its
    scheme [https] becomes [wss], and [http] becomes [ws]. Raises
    [Invalid_argument] for another scheme. *)

val websocket_url : ?base_url:string -> string -> string
(** [websocket_url path] is the URL of the WebSocket at [path] (such as
    [/realtime?model=gpt-realtime]), under [base_url] as {!url} gives
    it. *)

val query_value : string -> string
(** [query_value s] is [s] as the value of a URL's query: letters, digits
    and [-._~] as they are, the other bytes percent-encoded. *)

val headers : Openapi_runner.auth -> (string * string) list
(** [headers auth] is the credentials [auth] as headers, such as
    [Authorization: Bearer KEY] for [Openapi_runner.Token KEY]. A browser
    cannot send headers with a WebSocket: it sends an ephemeral key, from
    [Realtime.create_client_secret], as a subprotocol instead. *)

val encode : client_event -> string
(** [encode e] is the text of the event [e], with its [type]. *)

val decode : string -> server_event
(** [decode s] is the event whose text is [s]. Raises
    [Openapi_runner.Error] as an [Unexpected] error when [s] is not an
    event as the specification describes it. *)
