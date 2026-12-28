(* OpenAI's webhooks: a delivery signed with the webhook's secret, as
   Standard Webhooks says, checked and decoded; then what is refused. *)

module W = Openai_webhooks

let secret = "whsec_C2FVsBQIhrscChlQIMV+b5sSYspob7oD"
let now = 1_719_168_000.

let body =
  {|{"id":"evt_685343a1381c819085d44c354e1b330e","object":"event","created_at":1719168000,"type":"batch.completed","data":{"id":"batch_abc123"}}|}

let headers ?(secret = secret) body =
  [
    ("webhook-id", "wh_685342e6c53c8190a1be43f081506c52");
    ("webhook-timestamp", "1719168000");
    ( "webhook-signature",
      Openapi_runtime.Standard_webhooks.sign ~secret
        ~id:"wh_685342e6c53c8190a1be43f081506c52" ~timestamp:now body );
  ]

let show name ?(now = now) headers body =
  Printf.printf "%s: %s\n" name
    (match W.receive ~now ~secret ~headers body with
    | Ok { id; event = `Batch_completed e; _ } ->
        Printf.sprintf "%s, batch.completed, batch %s" id e.data.id
    | Ok { id; event; _ } -> Printf.sprintf "%s, %s" id (W.Event.type_ event)
    | Error e -> Format.asprintf "error: %a" W.pp_error e)

let () =
  show "batch completed" (headers body) body;
  let other =
    {|{"id":"evt_1","object":"event","created_at":1719168000,"type":"batch.teleported","data":{}}|}
  in
  show "an unknown type" (headers other) other;
  show "another body" (headers body) other;
  show "another secret" (headers ~secret:"whsec_d3Jvbmc=" body) body;
  show "an hour late" ~now:(now +. 3600.) (headers body) body;
  let bad = {|{"type":"batch.completed","data":3}|} in
  show "not an event" (headers bad) bad;
  Printf.printf "%d types, such as %s\n"
    (List.length W.Event.types)
    (String.concat ", "
       (List.filter
          (fun t -> String.starts_with ~prefix:"response." t)
          W.Event.types))
