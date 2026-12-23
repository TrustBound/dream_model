//// Check the initial schema before the example app writes any data.

import app/models/database_types.{WithSpace}
import app/models/oddity.{get_odd}
import dream_postgres/pool.{type Connection}

pub fn validate_database_types(connection: Connection) -> Nil {
  let assert Ok(WithSpace) = get_odd(WithSpace, connection)
  Nil
}
