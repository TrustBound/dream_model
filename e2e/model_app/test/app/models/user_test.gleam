//// Check the initial schema before the example app writes any data.

import app/models/user.{count}
import dream_postgres/pool.{type Connection}

pub fn validate_user(connection: Connection) -> Nil {
  let assert Ok(0) = count(connection)
  Nil
}
