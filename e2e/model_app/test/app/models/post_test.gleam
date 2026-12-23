//// Check the initial schema before the example app writes any data.

import app/models/post.{find_by_user}
import dream_postgres/pool.{type Connection}

pub fn validate_post(connection: Connection) -> Nil {
  let assert Ok([]) = find_by_user(1, connection)
  Nil
}
