//// The start-up checks of the app: they stop the app with a clear message
//// when the schema changed after dream_model generated the models.

import app/models/clash
import app/models/database_types
import app/models/oddity
import app/models/post
import app/models/sample
import app/models/user
import dream_postgres/boot_check.{check_schema, verify_queries}
import dream_postgres/error.{describe_error}
import dream_postgres/pool.{type Connection}
import gleam/list
import gleam/result.{map_error, try}

/// Compares the schema fingerprint of each model with the database, then
/// checks each query of each model against the database. It runs no query.
/// An error is the text of each problem, for a log line.
pub fn check_models(connection: Connection) -> Result(Nil, List(String)) {
  use Nil <- try(check_fingerprints(connection))
  check_queries(connection)
}

fn check_fingerprints(connection: Connection) -> Result(Nil, List(String)) {
  check_schema(connection, [
    user.schema_fingerprint,
    post.schema_fingerprint,
    sample.schema_fingerprint,
    oddity.schema_fingerprint,
    clash.schema_fingerprint,
    database_types.schema_fingerprint,
  ])
  |> map_error(list.map(_, describe_error))
}

fn check_queries(connection: Connection) -> Result(Nil, List(String)) {
  verify_queries(connection, [
    user.queries(),
    post.queries(),
    sample.queries(),
    oddity.queries(),
    clash.queries(),
  ])
  |> map_error(list.map(_, describe_error))
}
