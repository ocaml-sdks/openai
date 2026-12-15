(** The Live API's events, without I/O.

    A Live session (GPT-Live, in alpha) is a voice conversation over a
    WebSocket: the client sends events, such as [session.start] and
    [session.input_audio.append], and the server sends others, such as
    [session.started] and [session.output_audio.delta], each as a text
    message holding a JSON object. A session has up to three kinds of
    WebSockets, each with its own events:

    - {!Primary}, the session itself: its first event, [session.start],
      gives the model, such as [gpt-live-1.1], and the session's settings;
    - {!Sideband}, attached to a session that runs, to watch and steer it
      from a server, without its audio input;
    - {!Fork}, a new session that starts from a stored one ([store] set
      when it started).

    This module gives the URL of each, and each event to and from its
    text. The transports of [Openai_websocket_eio] and
    [Openai_websocket_lwt] send them. The credentials go in an
    [Authorization] header, as {!Openai_realtime.headers} gives them: Live
    reads no key in a subprotocol, so a browser cannot open these
    WebSockets. OpenAI points browsers to WebRTC
    ([Live.create]) instead. *)

module Primary : sig
  type client_event = Openai_api.Live.Live_client_event.case
  (** An event that the client sends. *)

  type server_event = Openai_api.Live.Live_server_event.case
  (** An event that the server sends. Those that were not known when these
      bindings were generated are [Other]; [Response_event] holds an event of
      a delegated Responses stream as it came. *)

  val url : ?base_url:string -> unit -> string
  (** [url ()] is the URL of a new session,
      [wss://api.openai.com/v1/live/sessions] under the default base URL.
      [base_url] is as for {!Openai_realtime.url}. *)

  val encode : client_event -> string
  (** [encode e] is the text of the event [e], with its [type]. *)

  val decode : string -> server_event
  (** [decode s] is the event whose text is [s]. Raises
      [Openapi_runner.Error] as an [Unexpected] error when [s] is not an
      event as the specification describes it. *)
end

module Sideband : sig
  type client_event = Openai_api.Live.Live_sideband_client_event.case
  type server_event = Openai_api.Live.Live_sideband_server_event.case

  val url :
    ?base_url:string ->
    ?graceful_close:bool ->
    session_id:string ->
    unit ->
    string
  (** [url ~session_id ()] is the URL of a sideband attached to the session
      [session_id], such as
      [wss://api.openai.com/v1/live/sessions/live_123/attach].
      [graceful_close] asks for a WebSocket closing handshake when the
      session ends. *)

  val encode : client_event -> string
  val decode : string -> server_event
end

module Fork : sig
  type client_event = Openai_api.Live.Live_fork_client_event.case
  (** An event that the client sends: the first is [session.start], with
      overrides of the stored session's settings, which may be empty. *)

  type server_event = Primary.server_event

  val url : ?base_url:string -> session_id:string -> unit -> string
  (** [url ~session_id ()] is the URL of a fork of the stored session
      [session_id], such as
      [wss://api.openai.com/v1/live/sessions/live_123/fork]. *)

  val encode : client_event -> string
  val decode : string -> server_event
end
