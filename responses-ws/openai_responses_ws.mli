(** The Responses API over WebSocket, without I/O.

    A WebSocket to [/v1/responses] carries many responses, one after the
    other or several at once: the client sends a [response.create] event
    for each, with the body of [Responses.create], and the server answers
    with the events of the response's stream, as [stream: true] gives
    them over HTTP, until [response.completed], [response.incomplete] or
    [response.failed]. A turn that follows sends [previous_response_id]
    and its new input only, which the connection keeps at hand for an
    hour at most, the most that a connection lasts.

    Responses with the same [stream_id], a lane that the client names,
    run one after the other; those of different lanes may run at once,
    and their events interleave, each with its lane's [stream_id]. A
    [response.steer] event adds input to a response that runs, which
    the server acknowledges with [response.steer.accepted] or
    [response.steer.failed].

    This module gives the URL, and each event to and from its text. The
    transports of [Openai_websocket_eio] and [Openai_websocket_lwt] send
    them. The credentials go in an [Authorization] header, as
    {!Openai_realtime.headers} gives them: the server reads no key in a
    subprotocol, so a browser cannot open this WebSocket. *)

type client_event = Openai_api.Responses.Responses_client_event.case
(** An event that the client sends: [Response_create], whose [stream]
    and [background] are not used over WebSocket, or [Response_steer]. *)

(** An event that the server sends. *)
type event =
  | Stream of Openai_api.Responses.Response_stream_event.case
      (** An event of a response's stream, the same as over HTTP. *)
  | Error of Openai_api.Responses.Response_ws_error.t
      (** A request's error, such as a [previous_response_id] that is not
          known, with its HTTP status; the connection goes on. *)
  | Steer_accepted of Openai_api.Responses.Response_steer_accepted_event.t
  | Steer_pending of Openai_api.Responses.Response_steer_pending_event.t
  | Steer_failed of Openai_api.Responses.Response_steer_failed_event.t

type server_event = {
  stream_id : string option;
      (** The lane of the response, when its [response.create] named one. *)
  event : event;
}

val url : ?base_url:string -> unit -> string
(** [url ()] is the URL of the WebSocket,
    [wss://api.openai.com/v1/responses] under the default base URL.
    [base_url] is as for {!Openai_realtime.url}. *)

val encode : client_event -> string
(** [encode e] is the text of the event [e], with its [type]. *)

val decode : string -> server_event
(** [decode s] is the event whose text is [s]. Raises
    [Openapi_runner.Error] as an [Unexpected] error when [s] is not an
    event as the specification describes it. *)
