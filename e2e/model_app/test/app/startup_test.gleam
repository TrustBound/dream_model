//// Check the initial schema before the example app writes any data.

import app/startup.{validate_models}
import dream_postgres/pool.{type Connection}

pub fn validate_startup(connection: Connection) -> Nil {
  let assert Ok(Nil) = validate_models(connection)
  Nil
}
