//// Runs SQL whose columns and parameters are known only at run time, for
//// the tools that check the analysis against real data: the harness, the
//// corpus run and the fuzz run.
////
//// dream_postgres reads each column with a codec of its type, so these
//// functions turn each column into what the checks need in SQL: its text,
//// or whether it is NULL. A parameter is sent as text with a `custom`
//// codec named after its type, so PostgreSQL parses the text as it would
//// in a SQL literal.

import dream_errors.{type Error}
import dream_postgres/codec.{type Codec, array, custom, nullable, text}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection, run_with_connection}
import dream_postgres/query.{
  type Query, affected, all, one, parameter, query, run_sql,
}
import dream_postgres/row.{type Row, column, row, single}
import gleam/function.{identity}
import gleam/int.{to_string}
import gleam/list.{index_map, map, repeat, reverse, try_fold, try_map}
import gleam/option.{type Option, is_none}
import gleam/result
import gleam/string.{join}

/// A parameter of a statement: the oid of its type and its text, or `None`
/// for NULL.
pub type TextParameter {
  TextParameter(type_oid: Int, value: Option(String))
}

/// Runs `sql`, which has `column_count` result columns, and gives each
/// cell as text, `None` for NULL.
pub fn text_rows(
  sql: String,
  column_count: Int,
  connection: Connection,
) -> Result(List(List(Option(String))), Error(PostgresError)) {
  query(wrapped(sql, column_count, "::text"))
  |> all(single(array(nullable(text))), connection)
}

/// Runs `sql` with `parameters`, and gives for each row whether each of its
/// columns is NULL. `column_types` are the type oids of the result columns,
/// in order. The SQL runs as it is written. A statement with no result
/// columns runs and gives no rows.
pub fn null_flags(
  sql: String,
  parameters: List(TextParameter),
  column_types: List(Int),
  connection: Connection,
) -> Result(List(List(Bool)), Error(PostgresError)) {
  use statement <- result.try(with_parameters(
    query(sql),
    parameters,
    connection,
  ))
  case column_types {
    [] -> affected(statement, connection) |> result.replace([])
    _ -> {
      use codecs <- result.try(try_map(column_types, text_codec(_, connection)))
      all(statement, null_flags_reader(codecs, []), connection)
    }
  }
}

/// Runs `next` on one connection inside a transaction that is rolled back
/// after it.
pub fn in_rolled_back_transaction(
  connection: Connection,
  run next: fn(Connection) -> a,
) -> Result(a, Error(PostgresError)) {
  run_with_connection(connection, run: fn(held) {
    let _ = run_sql("BEGIN", held)
    let result = next(held)
    let _ = run_sql("ROLLBACK", held)
    result
  })
}

// A reader of whether each column is NULL, one codec for each column.
fn null_flags_reader(
  codecs: List(Codec(Option(String))),
  read: List(Bool),
) -> Row(List(Bool)) {
  case codecs {
    [] -> row(reverse(read))
    [codec, ..rest] ->
      column(codec, fn(value) {
        null_flags_reader(rest, [is_none(value), ..read])
      })
  }
}

// `WITH q(c1, .., cn) AS (sql) SELECT ARRAY[c1<suffix>, .., cn<suffix>]
// FROM q`: the columns renamed by position, so duplicate or odd names do
// not matter. A data-modifying statement may stand in a WITH.
fn wrapped(sql: String, column_count: Int, suffix: String) -> String {
  let names =
    repeat(Nil, column_count)
    |> index_map(fn(_, index) { "c" <> to_string(index + 1) })
  "WITH q("
  <> join(names, ", ")
  <> ") AS ("
  <> sql
  <> ") SELECT ARRAY["
  <> join(map(names, fn(name) { name <> suffix }), ", ")
  <> "] FROM q"
}

fn with_parameters(
  statement: Query,
  parameters: List(TextParameter),
  connection: Connection,
) -> Result(Query, Error(PostgresError)) {
  try_fold(parameters, statement, fn(statement, given) {
    use codec <- result.map(text_codec(given.type_oid, connection))
    parameter(statement, codec, given.value)
  })
}

/// A codec that reads and writes the text form of the type, or NULL. A
/// domain reaches the server as its base type, so the codec names the
/// base type.
fn text_codec(
  type_oid: Int,
  connection: Connection,
) -> Result(Codec(Option(String)), Error(PostgresError)) {
  use type_name <- result.map(base_type_name(type_oid, connection))
  nullable(custom(type_name:, to_text: identity, from_text: Ok, placeholder: ""))
}

fn base_type_name(
  type_oid: Int,
  connection: Connection,
) -> Result(String, Error(PostgresError)) {
  query(
    "WITH RECURSIVE chain(oid, name, kind, base) AS (
  SELECT oid, typname::text, typtype, typbasetype FROM pg_catalog.pg_type
  WHERE oid = $1
  UNION ALL
  SELECT t.oid, t.typname::text, t.typtype, t.typbasetype
  FROM pg_catalog.pg_type t JOIN chain ON t.oid = chain.base
)
SELECT name FROM chain WHERE kind <> 'd'",
  )
  |> parameter(codec.int, type_oid)
  |> one(single(text), connection)
}
