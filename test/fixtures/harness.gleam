//// Runs a query on real data and checks the analysis against it, the same
//// as the proof of concept's harness: no column typed never NULL may
//// return NULL, a hinted column that returns NULL breaks its promise, and
//// every `Option` parameter must accept NULL.
////
//// Each run is inside a transaction that is rolled back.

import dream_errors.{type Error}
import dream_model/decision.{type Column, type Parameter, NotNullHint}
import dream_model/explanation.{type Analysis}
import dream_postgres/error.{type PostgresError, format_error, get_sql_state}
import dream_postgres/pool.{type Connection}
import dream_postgres/query.{run_sql}
import dream_postgres/sql_state.{sql_state_to_string}
import fixtures/promises.{broken_promise_to_string, validate_row}
import fixtures/text_runner.{
  type TextParameter, TextParameter, in_rolled_back_transaction, null_flags,
}
import gleam/list.{
  append, contains, filter, filter_map, flat_map, index_map, length, repeat,
  try_fold, unique, zip,
}
import gleam/option.{type Option, None, Some}
import gleam/result.{flatten, map_error, try}
import gleam/string.{inspect}

/// What the data checks found.
pub type Outcome {
  /// Every check passed.
  Sound
  /// A column typed never NULL returned NULL, or PostgreSQL rejected NULL
  /// for an `Option` parameter.
  Broken(problems: List(String))
  /// A hinted column returned NULL, and the row check reported it.
  PromiseEnforced(message: String)
  /// A run failed with an error that the checks do not expect.
  RunFailed(message: String)
}

/// The SQLSTATE codes of a run that the data itself rejects: the run is
/// skipped, as in the proof of concept.
const rejected_by_data = [
  "23502", "23514", "23505", "23503", "22P02", "22003", "P0001", "21000",
  "44000",
]

/// The SQLSTATE codes that show a NULL parameter was rejected. 44000 is a
/// view's WITH CHECK OPTION.
const null_rejected = ["23502", "23514", "P0001", "44000"]

type Found {
  Found(breaks: List(String), promises: List(String))
}

/// Runs the query on each data set with each parameter set, and checks
/// the analysis. With no parameter sets, every parameter is `"1"`.
pub fn check(
  analysis: Analysis,
  name: String,
  sql: String,
  data_sets: List(#(String, String)),
  parameter_sets: Option(List(List(Option(String)))),
  reset: String,
  connection: Connection,
) -> Outcome {
  let count = length(analysis.parameters)
  let parameter_sets = option.unwrap(parameter_sets, [repeat(Some("1"), count)])
  let runs =
    flat_map(data_sets, fn(data_set) {
      list.map(parameter_sets, fn(parameters) { #(data_set, parameters) })
    })
  let checked =
    try_fold(runs, Found([], []), fn(found, run) {
      let #(#(label, setup), parameters) = run
      check_run(
        analysis,
        name,
        sql,
        label,
        setup,
        parameters,
        reset,
        connection,
      )
      |> result.map(fn(more) {
        Found(
          append(found.breaks, more.breaks),
          append(found.promises, more.promises),
        )
      })
    })
  case checked {
    Error(message) -> RunFailed(message)
    Ok(found) -> {
      let first_parameters = list.first(parameter_sets) |> result.unwrap([])
      let first_data_set = list.first(data_sets) |> result.unwrap(#("", ""))
      let parameter_breaks =
        check_parameters(
          analysis,
          sql,
          first_data_set,
          first_parameters,
          reset,
          connection,
        )
      decide(append(found.breaks, parameter_breaks), found.promises)
    }
  }
}

fn decide(breaks: List(String), promises: List(String)) -> Outcome {
  case unique(breaks), promises {
    [_, ..] as breaks, _ -> Broken(breaks)
    [], [first, ..] -> PromiseEnforced(first)
    [], [] -> Sound
  }
}

fn check_run(
  analysis: Analysis,
  name: String,
  sql: String,
  label: String,
  setup: String,
  parameters: List(Option(String)),
  reset: String,
  connection: Connection,
) -> Result(Found, String) {
  let ran = run(analysis, sql, setup, parameters, reset, connection)
  check_execution(ran, label, analysis, name, parameters)
}

fn check_rows(
  columns: List(Column),
  rows: List(List(Option(String))),
  name: String,
  label: String,
  parameters: List(Option(String)),
) -> Found {
  let breaks =
    flat_map(rows, fn(row) {
      zip(columns, row)
      |> filter_map(fn(pair) {
        let #(column, value) = pair
        check_row_value(value, column, label, parameters)
      })
    })
  let hints =
    list.map(columns, fn(column) {
      #(column.name, column.reason == NotNullHint)
    })
  let promises =
    filter_map(rows, fn(row) {
      validate_row(hints, name, row)
      |> map_error(fn(promise) {
        broken_promise_to_string(promise) <> " (data: " <> label <> ")"
      })
      |> flip
    })
  Found(breaks, promises)
}

fn flip(checked: Result(Nil, String)) -> Result(String, Nil) {
  case checked {
    Ok(Nil) -> Error(Nil)
    Error(message) -> Ok(message)
  }
}

/// Every `Option` parameter must accept NULL: the run with NULL in its
/// place must not fail with a NOT NULL, CHECK or trigger error. The run
/// with the base parameters must pass first; otherwise the error does not
/// come from the NULL, for example an INSERT that leaves out a NOT NULL
/// column.
fn check_parameters(
  analysis: Analysis,
  sql: String,
  data_set: #(String, String),
  base: List(Option(String)),
  reset: String,
  connection: Connection,
) -> List(String) {
  let base = get_parameter_inputs(base, analysis)
  let base_run = run(analysis, sql, data_set.1, base, reset, connection)
  case base_run {
    Ok(_) ->
      check_null_parameters(analysis, sql, data_set, base, reset, connection)
    Error(_) -> []
  }
}

fn check_null_parameters(
  analysis: Analysis,
  sql: String,
  data_set: #(String, String),
  base: List(Option(String)),
  reset: String,
  connection: Connection,
) -> List(String) {
  analysis.parameters
  |> filter(fn(parameter) { parameter.optional })
  |> filter_map(fn(parameter) {
    let parameters =
      index_map(base, fn(value, index) {
        check_parameter_value(index, parameter, value)
      })
    let ran = run(analysis, sql, data_set.1, parameters, reset, connection)
    case ran {
      Error(error) -> check_null_error(error, parameter)
      Ok(_) -> Error(Nil)
    }
  })
}

/// Runs the statement inside a transaction that is rolled back, after the
/// reset and the setup of the data set. Each row gives `None` for a NULL
/// column and `Some("")` for any other value: the checks read only
/// whether a column is NULL.
fn run(
  analysis: Analysis,
  sql: String,
  setup: String,
  parameters: List(Option(String)),
  reset: String,
  connection: Connection,
) -> Result(List(List(Option(String))), Error(PostgresError)) {
  in_rolled_back_transaction(connection, run: fn(held) {
    use _ <- try(run_unless_empty(reset, held))
    use _ <- try(run_unless_empty(setup, held))
    null_flags(
      sql,
      zip(analysis.parameters, parameters) |> list.map(text_parameter),
      list.map(analysis.columns, column_type),
      held,
    )
    |> result.map(list.map(_, list.map(_, null_flag_value)))
  })
  |> flatten
}

fn column_type(column: Column) -> Int {
  column.type_oid
}

fn text_parameter(pair: #(Parameter, Option(String))) -> TextParameter {
  let #(parameter, value) = pair
  TextParameter(type_oid: parameter.type_oid, value:)
}

fn run_unless_empty(
  sql: String,
  connection: Connection,
) -> Result(Nil, Error(PostgresError)) {
  case sql {
    "" -> Ok(Nil)
    _ -> run_sql(sql, connection)
  }
}

fn null_flag_value(is_null: Bool) -> Option(String) {
  case is_null {
    True -> None
    False -> Some("")
  }
}

fn code(error: Error(PostgresError)) -> String {
  get_sql_state(error)
  |> option.map(sql_state_to_string)
  |> option.unwrap("")
}

fn check_execution(
  ran: Result(List(List(Option(String))), Error(PostgresError)),
  label: String,
  analysis: Analysis,
  name: String,
  parameters: List(Option(String)),
) -> Result(Found, String) {
  case ran {
    Error(error) -> check_run_error(error, label)
    Ok(rows) -> Ok(check_rows(analysis.columns, rows, name, label, parameters))
  }
}

fn check_run_error(
  error: Error(PostgresError),
  label: String,
) -> Result(Found, String) {
  case contains(rejected_by_data, code(error)) {
    True -> Ok(Found([], []))
    False -> Error("run failed on " <> label <> ": " <> format_error(error))
  }
}

fn check_row_value(
  value: Option(String),
  column: Column,
  label: String,
  parameters: List(Option(String)),
) -> Result(String, Nil) {
  case value, is_required_column(column) {
    None, True ->
      Ok(
        "'"
        <> column.name
        <> "' typed never NULL but NULL came back (data: "
        <> label
        <> ", params: "
        <> inspect(parameters)
        <> ")",
      )
    _, _ -> Error(Nil)
  }
}

fn get_parameter_inputs(
  base: List(Option(String)),
  analysis: Analysis,
) -> List(Option(String)) {
  case base {
    [] -> repeat(Some("1"), length(analysis.parameters))
    _ -> base
  }
}

fn check_parameter_value(
  index: Int,
  parameter: Parameter,
  value: Option(String),
) -> Option(String) {
  case index + 1 == parameter.position {
    True -> None
    False -> value
  }
}

fn check_null_error(
  error: Error(PostgresError),
  parameter: Parameter,
) -> Result(String, Nil) {
  case contains(null_rejected, code(error)) {
    True ->
      Ok(
        "$"
        <> inspect(parameter.position)
        <> " typed Option but PostgreSQL rejected NULL: "
        <> format_error(error),
      )
    False -> Error(Nil)
  }
}

fn is_required_column(column: Column) -> Bool {
  column.not_null && column.reason != NotNullHint
}
