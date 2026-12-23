//// Use one schema per example so that parallel tests can reuse the
//// same names. The database and both analyzer sessions share this path.

import dream_model/explanation.{type Session, start_session, stop_session}
import dream_postgres/pool.{type Connection}
import dream_postgres/query.{run_sql}
import fixtures/servers.{close, connect, default_database}
import fixtures/tree_server.{type Server, Observe, with_endpoint}
import gleam/int.{absolute_value, to_string}

pub fn with_tree_schema(
  version: Int,
  setup: String,
  next: fn(Session, Connection, Server) -> a,
) -> a {
  let schema = "tree_" <> to_string(absolute_value(unique_integer()))
  let admin = connect(version, default_database)
  let assert Ok(Nil) =
    run_sql(
      "CREATE SCHEMA " <> schema <> "; SET search_path TO " <> schema,
      admin,
    )
  case setup {
    "" -> Nil
    _ -> {
      let assert Ok(Nil) = run_sql(setup, admin)
      Nil
    }
  }
  let result =
    with_endpoint(version, default_database, schema, Observe, fn(url, server) {
      let assert Ok(session) = start_session(url)
      let value = next(session, admin, server)
      stop_session(session)
      value
    })
  let assert Ok(Nil) = run_sql("DROP SCHEMA " <> schema <> " CASCADE", admin)
  close(admin)
  result
}

@external(erlang, "erlang", "unique_integer")
fn unique_integer() -> Int
