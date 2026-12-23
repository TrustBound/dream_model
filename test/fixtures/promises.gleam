//// Compare real rows with the promises in SQL hints. This check belongs
//// to the test harness. Generated modules enforce promises in their codecs.

import gleam/list.{find, zip}
import gleam/option.{type Option, None}
import gleam/result.{map}

/// A NULL in a column that a `-- not null:` hint promised is never NULL.
pub type BrokenPromise {
  BrokenPromise(query_name: String, column: String)
}

/// Checks one row of results against the `-- not null:` hints, the same
/// way the generated row reader does: a NULL in a hinted column is an error.
pub fn validate_row(
  columns: List(#(String, Bool)),
  query_name: String,
  row: List(Option(String)),
) -> Result(Nil, BrokenPromise) {
  zip(columns, row)
  |> find(is_broken_promise)
  |> map(create_broken_promise(_, query_name))
  |> result_to_refusal
}

/// Returns the message of a broken promise.
pub fn broken_promise_to_string(promise: BrokenPromise) -> String {
  promise.query_name
  <> ": the SQL file promised '"
  <> promise.column
  <> "' is never NULL, and PostgreSQL returned NULL"
}

fn result_to_refusal(found: Result(a, Nil)) -> Result(Nil, a) {
  case found {
    Ok(value) -> Error(value)
    Error(Nil) -> Ok(Nil)
  }
}

fn is_broken_promise(pair: #(#(String, Bool), Option(String))) -> Bool {
  pair.1 == None && pair.0.1
}

fn create_broken_promise(pair: #(#(String, Bool), Option(String)), query_name) {
  BrokenPromise(query_name:, column: pair.0.0)
}
