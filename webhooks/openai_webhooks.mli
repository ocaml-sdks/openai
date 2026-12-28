(** OpenAI's webhooks: their signatures, and their events.

    OpenAI sends the events that a project's webhook subscribes to, such
    as a batch completed or a background response done, to its URL, as
    [POST] requests whose body is the event, in JSON. It signs each as the
    Standard Webhooks specification says, with the webhook's signing
    secret, [whsec_...], which the dashboard shows when the webhook is
    made: the headers [webhook-id], [webhook-timestamp] and
    [webhook-signature]. {!receive} checks the signature against the body
    as received, before anything reads it, refuses a delivery sent too
    long ago, and decodes the event. The check is
    [Openapi_runtime.Standard_webhooks]'s. *)

module Event = Event

type delivery = {
  id : string;
      (** The delivery's ID, [webhook-id]: the same when OpenAI sends it
          again, by which a server can tell that it has seen it. *)
  timestamp : float;  (** When it was sent, in seconds since the epoch. *)
  event : Event.t;
}

type error = [ Openapi_runtime.Standard_webhooks.error | `Bad_payload of string ]
(** A missing header, a bad secret, a wrong signature, or a delivery sent
    too long before or after [now] (see
    [Openapi_runtime.Standard_webhooks.error]), or a body that is not an
    event. *)

val receive :
  ?previous_secret:string ->
  ?tolerance:float ->
  now:float ->
  secret:string ->
  headers:(string * string) list ->
  string ->
  (delivery, error) result
(** [receive ~now ~secret ~headers body] checks a delivery and reads it.
    [secret] is the webhook's signing secret, [whsec_...]; while a new one
    replaces it, [previous_secret] is accepted too. The delivery must have
    been sent within [tolerance] seconds of [now] (300 by default), the
    time in seconds since the epoch, such as [Unix.gettimeofday ()].
    Header names are matched in any case. *)

val pp_error : Format.formatter -> error -> unit
