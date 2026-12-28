module Event = Event
module W = Openapi_runtime.Standard_webhooks

type delivery = { id : string; timestamp : float; event : Event.t }
type error = [ W.error | `Bad_payload of string ]

let receive ?previous_secret ?tolerance ~now ~secret ~headers body =
  match W.verify ?previous_secret ?tolerance ~now ~secret ~headers body with
  | Error e -> Error e
  | Ok (id, timestamp) -> (
      match Event.decode body with
      | Ok event -> Ok { id; timestamp; event }
      | Error m -> Error (`Bad_payload m))

let pp_error ppf : error -> unit = function
  | `Bad_payload m -> Format.fprintf ppf "not an event: %s" m
  | #W.error as e -> W.pp_error ppf e
