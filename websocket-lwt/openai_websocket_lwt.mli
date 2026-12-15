(** A Realtime or Live session, or responses, over WebSocket, with Lwt on Unix.

    {!connect} opens a session with a model, with the credentials and the
    base URL of an [Openai_lwt] client; {!send} sends the client's events,
    and {!receive} gives the server's, one at a time. One promise can send
    while another receives: a voice application sends audio as it comes,
    and plays what it receives.

    {[
      let hello client =
        let open Lwt.Syntax in
        let* s = Openai_websocket_lwt.connect client ~model:"gpt-realtime" in
        let* () =
          Openai_websocket_lwt.send s
            (Response_create
               (Openai_api.Realtime.Realtime_client_event_response_create.make ()))
        in
        let rec loop () =
          let* e = Openai_websocket_lwt.receive s in
          match e with
          | Some (Response_done _) | None -> Openai_websocket_lwt.close s
          | Some (Response_output_text_delta d) -> print_string d.delta; loop ()
          | Some _ -> loop ()
        in
        loop ()
    ]}

    A write to a connection that the server has closed raises the signal
    [SIGPIPE], which ends a program that does not handle it. A session
    therefore sets [SIGPIPE] to be ignored, when the program left it to
    its default action, as Eio does.

    {!Live} opens the sessions of the Live API (GPT-Live) the same way,
    and {!Responses} a WebSocket for the Responses API; {!send},
    {!receive} and {!close} work for them too. *)

type ('c, 's) session
(** A session whose client sends events of type ['c] and whose server
    sends events of type ['s]: a WebSocket connection. *)

type t = (Openai_realtime.client_event, Openai_realtime.server_event) session
(** A Realtime session. *)

val connect :
  ?authenticator:X509.Authenticator.t ->
  ?max_message:int ->
  Openai_lwt.Client.t ->
  model:string ->
  t Lwt.t
(** [connect client ~model] opens a session with the model [model], with
    the credentials, base URL and headers of [client]
    ({!Openai_realtime.url}). [authenticator] checks the server's
    certificate, by default against the system's CA certificates.
    [max_message] bounds the size of a message from the server, 16 MiB by
    default.

    The client's other settings, such as its retries and its credentials
    provider, do not apply: the connection is opened once. Fails with
    [Openapi_runner.Error]: as an API error, such as a [Status] error,
    when the server answers with an HTTP error rather than open the
    session; as a [Transport] error when the connection fails. OpenAI
    opens a session even for a wrong key: its first event is then an
    [error] event, after which it closes the session. *)

val of_channels :
  ?max_message:int ->
  ?headers:(string * string) list ->
  host:string ->
  target:string ->
  Lwt_io.input_channel * Lwt_io.output_channel ->
  t Lwt.t
(** [of_channels ~host ~target (ic, oc)] opens a session over a
    connection that is open already, such as a test's, by asking for
    [target], the path and query of the URL, at [host], with the headers
    [headers]. The session closes the channels when it ends. It fails as
    {!connect} does. *)

val send : ('c, 's) session -> 'c -> unit Lwt.t
(** [send s e] sends the event [e]. Fails with [Openapi_runner.Error] as a
    [Transport] error when the session is closed. *)

val receive : ('c, 's) session -> 's option Lwt.t
(** [receive s] is the next event from the server, or [None] once the
    session is closed. It answers the server's pings as it reads. Only one
    [receive] may wait at a time. An [error] event reports a problem of
    the client's or the server's; most leave the session open. Fails with
    [Openapi_runner.Error]: as an [Unexpected] error for a message that
    is not an event ({!Openai_realtime.decode}), after which the session
    goes on; as a [Transport] error when the connection ends before
    either side closed the session, or breaks the protocol.

    Cancelling a [receive] that waits, as a timeout does, closes the
    connection, since a message may be half read: to stop reading, call
    {!close}, whose answer the waiting [receive] reads. *)

val close : ('c, 's) session -> unit Lwt.t
(** [close s] closes the session, then the connection. It waits for the
    server's answer, 5 seconds at most, and drops the events that come
    before it. When a {!receive} is waiting, that [receive] gets those
    events instead, then [None], and closes the connection. Fails with
    [Openapi_runner.Error] as a [Transport] error when the connection is
    broken already, unless the server ended the session before. A
    session that ends otherwise, by the server or by a broken connection,
    closes its connection too. *)

val close_code : ('c, 's) session -> int option
(** [close_code s] is the code of the server's close frame, once
    {!receive} has read it, such as 1000 for a normal close; [None] before,
    or when the connection ended without one. *)

(** The Live API's sessions ({!Openai_live}): a voice conversation, the
    sideband that watches and steers it, and the fork of a stored one.

    The first event of a session, or of a fork, is [session.start], with
    the model of the session, such as [gpt-live-1.1]; the server answers
    [session.started], with the session's ID, after which the other
    events may go. To end a session, send [session.close] and receive
    until [session.closed], which holds its usage, then {!close}: after
    [session.closed], {!receive} gives [None] even when the server ends
    the connection without a WebSocket close. A wrong key is refused when
    the connection opens, as a [Status] error. *)
module Live : sig
  type primary =
    (Openai_live.Primary.client_event, Openai_live.Primary.server_event) session

  type sideband =
    ( Openai_live.Sideband.client_event,
      Openai_live.Sideband.server_event )
    session

  type fork =
    (Openai_live.Fork.client_event, Openai_live.Fork.server_event) session

  val connect :
    ?authenticator:X509.Authenticator.t ->
    ?max_message:int ->
    Openai_lwt.Client.t ->
    primary Lwt.t
  (** [connect client] opens a new session ({!Openai_live.Primary.url}),
      as {!Openai_websocket_lwt.connect} does. *)

  val attach :
    ?authenticator:X509.Authenticator.t ->
    ?max_message:int ->
    ?graceful_close:bool ->
    Openai_lwt.Client.t ->
    session_id:string ->
    sideband Lwt.t
  (** [attach client ~session_id] opens a sideband attached to the session
      [session_id] ({!Openai_live.Sideband.url}). It first gets the events
      of the last 3 seconds again. *)

  val fork :
    ?authenticator:X509.Authenticator.t ->
    ?max_message:int ->
    Openai_lwt.Client.t ->
    session_id:string ->
    fork Lwt.t
  (** [fork client ~session_id] opens a new session that starts from the
      stored session [session_id] ({!Openai_live.Fork.url}). *)

  val of_channels :
    ?max_message:int ->
    ?headers:(string * string) list ->
    host:string ->
    target:string ->
    Lwt_io.input_channel * Lwt_io.output_channel ->
    primary Lwt.t
  (** [of_channels] is {!Openai_websocket_lwt.of_channels} for a Live
      session. *)
end

(** The Responses API over WebSocket ({!Openai_responses_ws}): one
    connection for many responses, each started by a [response.create]
    event, whose events come as over HTTP with [stream: true]. A turn that
    follows another sends its [previous_response_id] and new input only.
    The server does not end the connection after a response: {!close}
    does, and OpenAI ends it after 60 minutes. A wrong key is refused
    when the connection opens, as a [Status] error. *)
module Responses : sig
  type t =
    (Openai_responses_ws.client_event, Openai_responses_ws.server_event) session

  val connect :
    ?authenticator:X509.Authenticator.t ->
    ?max_message:int ->
    Openai_lwt.Client.t ->
    t Lwt.t
  (** [connect client] opens the WebSocket ({!Openai_responses_ws.url}),
      as {!Openai_websocket_lwt.connect} does. *)

  val of_channels :
    ?max_message:int ->
    ?headers:(string * string) list ->
    host:string ->
    target:string ->
    Lwt_io.input_channel * Lwt_io.output_channel ->
    t Lwt.t
  (** [of_channels] is {!Openai_websocket_lwt.of_channels} for the
      Responses API. *)
end

(**/**)

module Private : sig
  (** websocket's IO over Lwt_io's channels, for the tests' server. *)
  module Io : sig
    include
      Cohttp.S.IO with type 'a t = 'a Lwt.t and type oc = Lwt_io.output_channel

    val input : ?name:string -> Lwt_io.input_channel -> ic
  end
end
