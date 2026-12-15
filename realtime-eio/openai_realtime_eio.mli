(** A Realtime session over WebSocket, with Eio.

    {!connect} opens a session with a model, with the credentials and the
    base URL of an [Openai_eio] client; {!send} sends the client's events,
    and {!receive} gives the server's, one at a time. One fiber can send
    while another receives: a voice application sends audio as it comes,
    and plays what it receives.

    {[
      let hello ~sw ~net client =
        let s = Openai_realtime_eio.connect ~sw ~net client ~model:"gpt-realtime" in
        Openai_realtime_eio.send s
          (Response_create
             (Openai_api.Realtime.Realtime_client_event_response_create.make ()));
        let rec loop () =
          match Openai_realtime_eio.receive s with
          | Some (Response_done _) | None -> Openai_realtime_eio.close s
          | Some (Response_output_text_delta d) -> print_string d.delta; loop ()
          | Some _ -> loop ()
        in
        loop ()
    ]} *)

type t
(** A session: a WebSocket connection. *)

val connect :
  sw:Eio.Switch.t ->
  net:_ Eio.Net.t ->
  ?authenticator:X509.Authenticator.t ->
  ?max_message:int ->
  Openai_eio.Client.t ->
  model:string ->
  t
(** [connect ~sw ~net client ~model] opens a session with the model
    [model], with the credentials, base URL and headers of [client]
    ({!Openai_realtime.url}). The connection belongs to [sw].
    [authenticator] checks the server's certificate, by default against
    the system's CA certificates. [max_message] bounds the size of a
    message from the server, 16 MiB by default.

    The client's other settings, such as its retries and its credentials
    provider, do not apply: the connection is opened once. Raises
    [Openapi_runner.Error]: as an API error, such as a [Status] error,
    when the server answers with an HTTP error rather than open the
    session; as a [Transport] error when the connection fails. OpenAI
    opens a session even for a wrong key: its first event is then an
    [error] event, after which it closes the session. *)

val of_flow :
  sw:Eio.Switch.t ->
  ?max_message:int ->
  ?headers:(string * string) list ->
  host:string ->
  target:string ->
  _ Eio.Flow.two_way ->
  t
(** [of_flow ~sw ~host ~target flow] opens a session over a connection
    [flow] that is open already, such as a test's, by asking for [target],
    the path and query of the URL, at [host], with the headers [headers].
    It writes to [flow] from a fiber of [sw]. It raises as {!connect}
    does. *)

val send : t -> Openai_realtime.client_event -> unit
(** [send s e] sends the event [e]. Raises [Openapi_runner.Error] as a
    [Transport] error when the session is closed. *)

val receive : t -> Openai_realtime.server_event option
(** [receive s] is the next event from the server, or [None] once the
    session is closed. It answers the server's pings as it reads. An
    [error] event reports a problem of the client's or the server's; most
    leave the session open. Raises
    [Openapi_runner.Error]: as an [Unexpected] error for a message that is
    not an event ({!Openai_realtime.decode}), after which the session goes
    on; as a [Transport] error when the connection ends before either side
    closed the session, or breaks the protocol. *)

val close : t -> unit
(** [close s] closes the session: the server then closes the connection,
    and {!receive} gives [None]. Raises [Openapi_runner.Error] as a
    [Transport] error when the connection is broken already. *)
