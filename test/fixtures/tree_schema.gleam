//// A schema of its own for one tree test, on the default database of a
//// server. The analyzer's two connections are separate sessions, so the
//// objects of a test are real tables in this schema, not temporary ones,
//// and both connections find them by their `search_path`.

import dream_model/postgres/tree.{tree_options}
import dream_postgres/config.{pool_size}
import dream_postgres/pool.{type Connection, start_pool, stop_pool}
import dream_postgres/query.{run_sql}
import dream_postgres/server_text.{
  type ServerTextConnection, start_connection, stop_connection,
}
import dream_postgres/url.{parse_database_url}
import fixtures/servers.{default_database}
import gleam/int

@external(erlang, "erlang", "unique_integer")
fn unique_integer() -> Int

/// Creates a schema, runs `setup` in it, and runs `next` with a tree
/// connection and a catalog connection whose `search_path` is the schema.
/// The schema is dropped after `next`, with everything in it.
pub fn with_tree_schema(
  version: Int,
  setup: String,
  next: fn(ServerTextConnection, Connection) -> a,
) -> a {
  let schema = "tree_" <> int.to_string(int.absolute_value(unique_integer()))
  let assert Ok(config) =
    parse_database_url(servers.url(version, default_database))
  let assert Ok(catalog_connection) = config |> pool_size(1) |> start_pool
  let assert Ok(Nil) =
    run_sql(
      "CREATE SCHEMA " <> schema <> "; SET search_path TO " <> schema,
      catalog_connection,
    )
  let _ = run_sql(setup, catalog_connection)
  let assert Ok(tree_connection) =
    start_connection(
      config,
      options: tree_options <> " -c search_path=" <> schema,
    )
  let result = next(tree_connection, catalog_connection)
  stop_connection(tree_connection)
  let assert Ok(Nil) =
    run_sql("DROP SCHEMA " <> schema <> " CASCADE", catalog_connection)
  stop_pool(catalog_connection)
  result
}
