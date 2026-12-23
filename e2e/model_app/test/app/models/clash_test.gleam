//// Check the initial schema before the example app writes any data.

import app/models/clash.{parameter, returning}
import dream_postgres/pool.{type Connection}
import gleam/option.{Some}

pub fn validate_clash(connection: Connection) -> Nil {
  let assert Ok(Some(37)) = parameter(37, connection)
  let assert Ok(clash.Connection(1, "x")) = returning(connection)
  Nil
}
