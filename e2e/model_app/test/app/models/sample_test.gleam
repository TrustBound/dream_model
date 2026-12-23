//// Check the initial schema before the example app writes any data.

import app/models/sample.{get_amount}
import dream_postgres/pool.{type Connection}

pub fn validate_sample(connection: Connection) -> Nil {
  let assert Ok("42.30") = get_amount("42.30", connection)
  Nil
}
