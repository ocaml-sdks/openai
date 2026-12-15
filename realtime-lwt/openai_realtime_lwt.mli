(** A Realtime session over WebSocket, with Lwt on Unix.

    {!connect} opens a session with a model, with the credentials and the
    base URL of an [Openai_lwt] client; {!send} sends the client's events,
    and {!receive} gives the server's, one at a time. One promise can send
    while another receives: a voice application sends audio as it comes,
    and plays what it receives.

    {[
      let hello client =
        let open Lwt.Syntax in
        let* s = Openai_realtime_lwt.connect client ~model:"gpt-realtime" in
        let* () =
          Openai_realtime_lwt.send s
            (Response_create
               (Openai_api.Realtime.Realtime_client_event_response_create.make ()))
        in
        let rec loop () =
          let* e = Openai_realtime_lwt.receive s in
          match e with
          | Some (Response_done _) | None -> Openai_realtime_lwt.close s
          | Some (Response_output_text_delta d) -> print_string d.delta; loop ()
          | Some _ -> loop ()
        in
        loop ()
    ]}

    A write to a connection that the server has closed raises the signal
    [SIGPIPE], which ends a program that does not handle it. A session
    therefore sets [SIGPIPE] to be ignored, when the program left it to
    its default action, as Eio does. *)

type t
(** A session: a WebSocket connection. *)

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

val send : t -> Openai_realtime.client_event -> unit Lwt.t
(** [send s e] sends the event [e]. Fails with [Openapi_runner.Error] as a
    [Transport] error when the session is closed. *)

val receive : t -> Openai_realtime.server_event option Lwt.t
(** [receive s] is the next event from the server, or [None] once the
    session is closed. It answers the server's pings as it reads. Only one
    [receive] may wait at a time. An [error] event reports a problem of
    the client's or the server's; most leave the session open. Fails with
    [Openapi_runner.Error]: as an [Unexpected] error for a message that
    is not an event ({!Openai_realtime.decode}), after which the session
    goes on; as a [Transport] error when the connection ends before
    either side closed the session, or breaks the protocol. *)

val close : t -> unit Lwt.t
(** [close s] closes the session, then the connection. It waits for the
    server's answer, 5 seconds at most, and drops the events that come
    before it. When a {!receive} is waiting, that [receive] gets those
    events instead, then [None], and closes the connection. Fails with
    [Openapi_runner.Error] as a [Transport] error when the connection is
    broken already. A session that ends otherwise, by the server or by a
    broken connection, closes its connection too. *)

(**/**)

module Private : sig
  (** websocket's IO over Lwt_io's channels, for the tests' server. *)
  module Io : sig
    include
      Cohttp.S.IO with type 'a t = 'a Lwt.t and type oc = Lwt_io.output_channel

    val input : Lwt_io.input_channel -> ic
  end
end
