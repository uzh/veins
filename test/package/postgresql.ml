(* veins.postgresql brings its Caqti driver along: connecting fails for want of
   a server, not of a driver. *)

module Db = Veins_postgresql.Pools.Make (struct
    let database () =
      Veins.Database.create
        (Veins.Label.create "root")
        (Veins.Url.create "postgresql://root@127.0.0.1:1/none")
    ;;
  end)

let () =
  Db.Pool.initialize ();
  let connected (_ : Caqti_lwt.connection) = Lwt_result.return () in
  match Lwt_main.run (Db.Pool.use (Veins.Label.create "root") connected) with
  | Error (`Connect_failed _) -> print_endline "postgresql: ok"
  | Error error -> failwith (Veins.Error.show_caqti error)
  | Ok () -> failwith "connected to a port nobody listens on"
;;
