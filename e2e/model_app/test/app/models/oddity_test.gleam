//// Check the initial schema before the example app writes any data.

import app/models/oddity.{load_labels}
import dream_postgres/pool.{type Connection}
import gleam/list.{length}

pub fn validate_oddity(connection: Connection) -> Nil {
  let assert Ok(labels) = load_labels(connection)
  let assert 100 = length(labels)
  Nil
}
