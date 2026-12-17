//// The PostgreSQL servers of docker-compose.yml: one per major version, on
//// port 5400 + version.
////
//// `DREAM_MODEL_TEST_VERSIONS` picks the versions that the database tests
//// run on, for example `DREAM_MODEL_TEST_VERSIONS="16 18"`. The default is
//// every supported version.
////
//// `DREAM_MODEL_TEST_DATABASE_PREFIX` puts a prefix before the name of each
//// database that the tests create, for example
//// `DREAM_MODEL_TEST_DATABASE_PREFIX=w1_`. Two test runs with different
//// prefixes can then use the same servers at the same time. The default is
//// no prefix. The prefix can hold only lowercase letters, digits and `_`.

import dream_postgres/config.{pool_size}
import dream_postgres/error.{describe_error}
import dream_postgres/pool.{type Connection, start_pool, stop_pool}
import dream_postgres/server_text.{
  type ServerTextConnection, start_connection, stop_connection,
}
import dream_postgres/url.{parse_database_url}
import gleam/int.{parse, to_string}
import gleam/list.{all, filter_map}
import gleam/result.{map, unwrap}
import gleam/string.{contains, length, split, to_graphemes}

@external(erlang, "dream_model_test_ffi", "read_environment_variable")
fn read_environment_variable(name: String) -> Result(String, Nil)

/// The versions that the tests run on when the variable is not set.
pub const default_versions = [16, 17, 18, 19]

/// The database that every server has.
pub const default_database = "dream_test"

/// Returns the versions from `DREAM_MODEL_TEST_VERSIONS`, or the default.
pub fn versions() -> List(Int) {
  read_environment_variable("DREAM_MODEL_TEST_VERSIONS")
  |> map(fn(text) {
    split(text, " ")
    |> filter_map(parse)
  })
  |> unwrap(default_versions)
}

/// Returns the prefix of the databases that the tests create, from
/// `DREAM_MODEL_TEST_DATABASE_PREFIX`, or "" when the variable is not set.
pub fn database_prefix() -> String {
  let prefix =
    read_environment_variable("DREAM_MODEL_TEST_DATABASE_PREFIX")
    |> unwrap("")
  let allowed = "abcdefghijklmnopqrstuvwxyz0123456789_"
  let valid =
    length(prefix) <= 20 && all(to_graphemes(prefix), contains(allowed, _))
  case valid {
    True -> prefix
    False ->
      panic as {
        "DREAM_MODEL_TEST_DATABASE_PREFIX can hold at most 20 lowercase letters, digits and _, not "
        <> prefix
      }
  }
}

/// Returns the name of a database that the tests create, with the prefix
/// of `DREAM_MODEL_TEST_DATABASE_PREFIX` before it.
pub fn database_name(name: String) -> String {
  database_prefix() <> name
}

/// Returns the URL of a database on the server of a version. The test
/// servers have no TLS.
pub fn url(version: Int, database: String) -> String {
  "postgresql://dream:dream@localhost:"
  <> to_string(5400 + version)
  <> "/"
  <> database
  <> "?sslmode=disable"
}

/// Starts a pool of one connection to a database on the server of a
/// version.
pub fn connect(version: Int, database: String) -> Connection {
  let assert Ok(config) = parse_database_url(url(version, database))
  let assert Ok(connection) = config |> pool_size(1) |> start_pool
  connection
}

/// Stops a pool that `connect` started.
pub fn close(connection: Connection) -> Nil {
  stop_pool(connection)
}

/// Starts a `server_text` connection to the default database of a version
/// with `options`, and a pool for the catalog queries, as the analyzer
/// opens them. `tree_options` makes PostgreSQL send the query tree of each
/// statement.
pub fn tree_connections(
  version: Int,
  options: String,
) -> #(ServerTextConnection, Connection) {
  let assert Ok(config) = parse_database_url(url(version, default_database))
  let assert Ok(tree_connection) = start_connection(config, options:)
  #(tree_connection, connect(version, default_database))
}

/// Stops the connections of `tree_connections`.
pub fn close_tree_connections(
  connections: #(ServerTextConnection, Connection),
) -> Nil {
  stop_connection(connections.0)
  stop_pool(connections.1)
}

/// Checks that the server of a version accepts connections.
pub fn check_reachable(version: Int) -> Result(Nil, String) {
  let assert Ok(config) = parse_database_url(url(version, default_database))
  case config |> pool_size(1) |> start_pool {
    Ok(connection) -> Ok(stop_pool(connection))
    Error(error) ->
      Error(
        "PostgreSQL "
        <> to_string(version)
        <> " is not reachable ("
        <> describe_error(error)
        <> "). Start the test servers with `make db-up`.",
      )
  }
}
