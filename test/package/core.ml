(* veins without a driver library, and the migration veins-gen wrote for
   check.sh: it compiles, and registered itself when it was linked, so its
   namespace is taken. *)

open Veins

module Db = Pools.Make (struct
    let database () =
      Database.create (Label.create "root") (Url.create "mariadb://127.0.0.1:1/none")
    ;;

    let database_pool_size = 1
    let expected_databases = 1

    module Driver = Driver.Generic
  end)

module Migrate = Migration.App.Make (Db)

let same_namespace =
  let open Migration in
  { namespace = Namespace.create "package_test"
  ; written_at = ptime_of_string "2026-01-01T00:00:00Z"
  ; steps = []
  }
;;

let () =
  match Migration.register same_namespace with
  | () -> failwith "the generated migration isn't registered"
  | exception Invalid_argument (_ : string) -> print_endline "core: ok"
;;
