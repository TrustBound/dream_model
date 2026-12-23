//// Check the initial schema before the example app writes any data.

import app/controllers/user_controller.{show}
import dream_postgres/pool.{type Connection}

pub fn validate_user_controller(connection: Connection) -> Nil {
  let assert 404 = show(99, connection).status
  Nil
}
