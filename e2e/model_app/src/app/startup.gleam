//// The start-up checks of the app: they stop the app with a clear message
//// when the schema changed after dream_model generated the models.

import app/models/clash
import app/models/database_types
import app/models/oddity
import app/models/post
import app/models/sample
import app/models/user
import dream_postgres/boot_check.{validate_queries, validate_schema}
import dream_postgres/error.{format_error}
import dream_postgres/pool.{type Connection}
import gleam/list.{map}
import gleam/result.{map_error, try}

/// Compares the schema fingerprint of each model with the database, then
/// checks each query of each model against the database. It runs no query.
/// An error is the text of each problem, for a log line.
///
/// ```gleam
/// import app/startup.{validate_models}
///
/// pub fn example(connection) {
///   validate_models(connection)
/// }
/// ```
pub fn validate_models(connection: Connection) -> Result(Nil, List(String)) {
  use Nil <- try(validate_fingerprints(connection))
  validate_model_queries(connection)
}

fn validate_fingerprints(connection: Connection) -> Result(Nil, List(String)) {
  validate_schema(
    [
      user.schema_fingerprint,
      post.schema_fingerprint,
      sample.schema_fingerprint,
      oddity.schema_fingerprint,
      clash.schema_fingerprint,
      database_types.schema_fingerprint,
    ],
    connection,
  )
  |> map_error(map(_, format_error))
}

fn validate_model_queries(connection: Connection) -> Result(Nil, List(String)) {
  validate_queries(
    [
      user.queries(),
      post.queries(),
      sample.queries(),
      oddity.queries(),
      clash.queries(),
    ],
    connection,
  )
  |> map_error(map(_, format_error))
}
