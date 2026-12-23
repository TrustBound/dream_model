//// A dedicated database and a temporary login with normal access to
//// PostgreSQL except for the extension metadata used by the generator.
//// Use a new name every time. Refuse a collision instead of reusing a role
//// or changing the catalogs of any other database.

import dream_postgres/query.{run_sql}
import fixtures/generator.{type Outcome, run_generator_in}
import fixtures/servers.{close, connect, default_database, url}
import gleam/bit_array.{base16_encode}
import gleam/string.{lowercase, replace}

pub fn run_with_restricted_catalog(version: Int, project: String) -> Outcome {
  let name = "model_restricted_" <> lowercase(base16_encode(random_bytes(12)))
  let admin = connect(version, default_database)
  let assert Ok(_) = run_sql("create database " <> name, admin)
  let assert Ok(_) =
    run_sql("create role " <> name <> " login password '" <> name <> "'", admin)
  let isolated = connect(version, name)
  let assert Ok(_) =
    run_sql("revoke select on pg_catalog.pg_extension from public", isolated)
  close(isolated)
  let restricted =
    replace(url(version, name), "dream:dream@", name <> ":" <> name <> "@")
  let outcome = run_generator_in([], project, [#("DATABASE_URL", restricted)])
  let assert Ok(_) = run_sql("drop database " <> name, admin)
  let assert Ok(_) = run_sql("drop role " <> name, admin)
  close(admin)
  outcome
}

@external(erlang, "crypto", "strong_rand_bytes")
fn random_bytes(count: Int) -> BitArray
