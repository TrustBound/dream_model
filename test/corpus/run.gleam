//// Runs dream_model over sqlc's PostgreSQL end-to-end test corpus on one
//// PostgreSQL version, the same way as the proof of concept's
//// `corpus.py`.
////
//// For every case: load the schema into a new database, split the query
//// files into named queries, rewrite sqlc's named parameters to `$n`, and
//// analyze each query. Then run each analyzed query four times: on the
//// empty tables, and after each of three fills with random rows (NULL in
//// the columns that allow it, foreign keys not checked). A finding is a
//// column typed never NULL that returns NULL, or an analysis that fails
//// for a reason other than PostgreSQL rejecting the query.
////
//// The counts are the ones of the proof of concept's `corpus-NN.json`.
//// `write_report` writes them to `build/corpus-results/corpus-NN.json`.

import corpus/sqlc.{type Case, load_cases, rewrite_parameters, split_queries}
import dream_errors.{type Error, get_cause, get_message, map_cause}
import dream_model/decision.{
  type Column, type Parameter, Table, column_reason_to_string,
}
import dream_model/explanation.{
  type Analysis, type AnalysisErrorCause, type Session, DatabaseError,
  load_explanation, start_session, stop_session,
}
import dream_postgres/error.{type PostgresError, format_error, get_sql_state}
import dream_postgres/pool.{type Connection}
import dream_postgres/query.{run_sql}
import dream_postgres/sql_state.{sql_state_to_string}
import fixtures/servers.{close, connect, database_name, default_database, url}
import fixtures/text_runner.{
  type TextParameter, TextParameter, in_rolled_back_transaction, null_flags,
  text_rows,
}
import fuzz/random.{type Random, between, chance, choose, numbers}
import gleam/dict.{type Dict, new, to_list, upsert}
import gleam/int.{compare, to_string}
import gleam/io.{println_error}
import gleam/list.{
  append, filter, filter_map, find, fold, key_find, key_set, length, reverse,
  sort, zip,
}
import gleam/option.{type Option, Some, is_some}
import gleam/result.{flatten, map_error, try}
import gleam/string.{join, replace, starts_with}
import simplifile.{type FileError, create_directory_all, write}

/// The counts of a corpus run.
pub type Stats {
  Stats(
    cases: Int,
    schema_failed: Int,
    queries: Int,
    skipped_parameters: Int,
    rejected_by_postgres: Int,
    analyzed: Int,
    analysis_crashes: Int,
    columns: Int,
    table_columns: Int,
    table_not_null: Int,
    table_option: Int,
    computed: Int,
    executions: Int,
    rows: Int,
    breaks: Int,
    parameters: Int,
    optional_parameters: Int,
    timeouts: Int,
  )
}

/// What a corpus run found.
pub type Report {
  Report(
    version: Int,
    stats: Stats,
    reasons: Dict(String, Int),
    findings: List(String),
  )
}

type State {
  State(report: Report, random: Random)
}

type Analyzed {
  Analyzed(name: String, sql: String, analysis: Analysis)
}

const parameter_values = [
  #(16, "true"),
  #(20, "1"),
  #(21, "1"),
  #(23, "1"),
  #(25, "a"),
  #(1043, "a"),
  #(1700, "1"),
  #(701, "1.5"),
  #(700, "1.5"),
  #(1114, "2026-01-01"),
  #(1184, "2026-01-01"),
  #(1082, "2026-01-01"),
  #(2950, "00000000-0000-0000-0000-000000000001"),
  #(114, "{}"),
  #(3802, "{}"),
]

const column_values = [
  #("int2", ["1", "2", "3"]),
  #("int4", ["1", "2", "3"]),
  #("int8", ["1", "2", "3"]),
  #("numeric", ["1", "2.5"]),
  #("float4", ["1.5"]),
  #("float8", ["1.5"]),
  #("text", ["'a'", "'b'"]),
  #("varchar", ["'a'", "'b'"]),
  #("bpchar", ["'a'"]),
  #("bool", ["true", "false"]),
  #("timestamp", ["now()"]),
  #("timestamptz", ["now()"]),
  #("date", ["current_date"]),
  #("uuid", ["gen_random_uuid()"]),
  #("json", ["'{}'"]),
  #("jsonb", ["'{}'"]),
  #("bytea", ["'\\x00'"]),
  #("citext", ["'a'"]),
  #("interval", ["'1 day'"]),
  #("inet", ["'127.0.0.1'"]),
  #("time", ["now()"]),
  #("money", ["1"]),
]

const columns_sql =
  "select c.relname, a.attname, t.typname, a.attnotnull, t.typtype, a.atttypid, n.nspname, coalesce(a.attgenerated, '') from pg_attribute a join pg_class c on c.oid = a.attrelid join pg_namespace n on n.oid = c.relnamespace join pg_type t on t.oid = a.atttypid where c.relkind in ('r','p') and a.attnum > 0 and not a.attisdropped and n.nspname not in ('pg_catalog','information_schema','pg_toast') order by c.oid, a.attnum"

// --- Random rows -----------------------------------------------------------

type FillColumn {
  FillColumn(
    name: String,
    type_name: String,
    not_null: Bool,
    type_kind: String,
    type_oid: String,
    generated: Bool,
  )
}

/// The database of the corpus run on each server, with the prefix of
/// `servers.database_name`.
pub fn database() -> String {
  database_name("corpus_check")
}

/// Runs the corpus on the server of a version, and drops its database at
/// the end. Fails when the corpus is not in build/corpus.
pub fn run(version: Int) -> Result(Report, String) {
  use cases <- try(load_cases())
  let empty =
    Report(
      version:,
      stats: Stats(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0),
      reasons: new(),
      findings: [],
    )
  let state =
    fold(cases, State(empty, random.new(7)), fn(state, corpus_case) {
      run_case(state, version, corpus_case)
    })
  let _ = recreate_database(version, False)
  Ok(state.report)
}

// --- Report ----------------------------------------------------------------

/// Returns the counts as `name value` pairs, in the order of the proof of
/// concept's `corpus-NN.json`.
pub fn stats_pairs(stats: Stats) -> List(#(String, Int)) {
  [
    #("cases", stats.cases),
    #("schema_failed", stats.schema_failed),
    #("queries", stats.queries),
    #("skipped_params", stats.skipped_parameters),
    #("rejected_by_postgres", stats.rejected_by_postgres),
    #("analyzed", stats.analyzed),
    #("analysis_crashes", stats.analysis_crashes),
    #("columns", stats.columns),
    #("table_columns", stats.table_columns),
    #("table_not_null", stats.table_not_null),
    #("table_option", stats.table_option),
    #("computed", stats.computed),
    #("executions", stats.executions),
    #("rows", stats.rows),
    #("breaks", stats.breaks),
    #("params", stats.parameters),
    #("optional_params", stats.optional_parameters),
    #("timeouts", stats.timeouts),
  ]
}

/// Returns the counts on one line, `name value, ...`.
pub fn summary(report: Report) -> String {
  "corpus on PostgreSQL "
  <> to_string(report.version)
  <> ": "
  <> stats_pairs(report.stats)
  |> list.map(fn(pair) { pair.0 <> " " <> to_string(pair.1) })
  |> join(", ")
}

/// Writes the report as JSON to `build/corpus-results/corpus-NN.json`.
pub fn write_report(report: Report) -> Result(Nil, FileError) {
  let directory = "build/corpus-results"
  let stats =
    stats_pairs(report.stats)
    |> list.map(fn(pair) { json_string(pair.0) <> ": " <> to_string(pair.1) })
  let reasons =
    to_list(report.reasons)
    |> sort(fn(left, right) { compare(right.1, left.1) })
    |> list.map(fn(pair) { json_string(pair.0) <> ": " <> to_string(pair.1) })
  let findings = list.map(report.findings, json_string)
  let text =
    "{\n \"stats\": {\n  "
    <> join(stats, ",\n  ")
    <> "\n },\n \"reasons\": {\n  "
    <> join(reasons, ",\n  ")
    <> "\n },\n \"findings\": [\n  "
    <> join(findings, ",\n  ")
    <> "\n ]\n}\n"
  use Nil <- try(create_directory_all(directory))
  write(directory <> "/corpus-" <> to_string(report.version) <> ".json", text)
}

fn recreate_database(version: Int, create: Bool) -> Result(Nil, String) {
  let database = database()
  let admin = connect(version, default_database)
  let done = {
    use _ <- try(run_sql(
      "drop database if exists " <> database <> " with (force)",
      admin,
    ))
    case create {
      // FILE_COPY does not write the template database into the WAL, so
      // the many databases of a run do not fill the disk with WAL.
      True ->
        run_sql(
          "create database " <> database <> " strategy = file_copy",
          admin,
        )
      False -> Ok(Nil)
    }
  }
  close(admin)
  done |> map_error(format_error)
}

/// Connects to the database of the corpus run, and sets the statement
/// timeout of its session.
fn connect_with_timeout(version: Int) -> Result(Connection, String) {
  let connection = connect(version, database())
  case run_sql("set statement_timeout = 3000", connection) {
    Ok(Nil) -> Ok(connection)
    Error(error) -> {
      close(connection)
      Error(format_error(error))
    }
  }
}

fn update_stats(state: State, change: fn(Stats) -> Stats) -> State {
  State(
    ..state,
    report: Report(..state.report, stats: change(state.report.stats)),
  )
}

fn add_finding(state: State, finding: String) -> State {
  State(
    ..state,
    report: Report(
      ..state.report,
      findings: append(state.report.findings, [finding]),
    ),
  )
}

fn run_case(state: State, version: Int, corpus_case: Case) -> State {
  let state =
    update_stats(state, fn(stats) { Stats(..stats, cases: stats.cases + 1) })
  let opened = {
    use Nil <- try(recreate_database(version, True))
    connect_with_timeout(version)
  }
  case opened {
    Error(message) ->
      add_finding(state, corpus_case.directory <> ": " <> message)
    Ok(connection) -> {
      let state = load_schema(state, version, corpus_case, connection)
      close(connection)
      state
    }
  }
}

fn load_schema(
  state: State,
  version: Int,
  corpus_case: Case,
  connection: Connection,
) -> State {
  case run_sql(corpus_case.schema, connection) {
    Error(error) -> {
      println_error("Schema rejected by PostgreSQL: " <> format_error(error))
      update_stats(state, fn(stats) {
        Stats(..stats, schema_failed: stats.schema_failed + 1)
      })
    }
    Ok(_) -> run_queries(state, version, corpus_case, connection)
  }
}

fn run_queries(
  state: State,
  version: Int,
  corpus_case: Case,
  connection: Connection,
) -> State {
  case start_session(url(version, database())) {
    Error(error) ->
      add_finding(
        state,
        corpus_case.directory
          <> ": the analyzer did not connect: "
          <> get_message(error),
      )
    Ok(analyzer) -> {
      let #(state, analyzed, analyzer) =
        split_queries(corpus_case.queries)
        |> fold(#(state, [], analyzer), fn(folded, named) {
          let #(state, analyzed, analyzer) = folded
          analyze_query(state, analyzer, corpus_case, named, analyzed)
        })
      stop_session(analyzer)
      let analyzed = reverse(analyzed)
      numbers(0, 3)
      |> fold(state, fn(state, round) {
        run_round(state, corpus_case, analyzed, round, connection)
      })
    }
  }
}

/// Runs every analyzed query once. Round 0 runs on the empty tables; each
/// later round first adds random rows.
fn run_round(
  state: State,
  corpus_case: Case,
  analyzed: List(Analyzed),
  round: Int,
  connection: Connection,
) -> State {
  let _ = run_sql("set session_replication_role = replica", connection)
  let state = case round > 0 {
    True -> fill(state, connection)
    False -> state
  }
  fold(analyzed, state, fn(state, query) {
    execute(state, corpus_case, query, connection)
  })
}

fn analyze_query(
  state: State,
  analyzer: Session,
  corpus_case: Case,
  named: #(String, String),
  analyzed: List(Analyzed),
) -> #(State, List(Analyzed), Session) {
  let #(name, body) = named
  let state =
    update_stats(state, fn(stats) { Stats(..stats, queries: stats.queries + 1) })
  case rewrite_parameters(body) {
    Error(Nil) -> #(
      update_stats(state, fn(stats) {
        Stats(..stats, skipped_parameters: stats.skipped_parameters + 1)
      }),
      analyzed,
      analyzer,
    )
    Ok(sql) -> {
      let #(state, found, analyzer) =
        decide(state, analyzer, corpus_case, name, sql)
      #(state, append(found, analyzed), analyzer)
    }
  }
}

fn decide(
  state: State,
  analyzer: Session,
  corpus_case: Case,
  name: String,
  sql: String,
) -> #(State, List(Analyzed), Session) {
  case load_explanation(sql, analyzer) {
    Ok(#(analysis, analyzer)) -> #(
      count_analysis(state, analysis),
      [Analyzed(name, sql, analysis)],
      analyzer,
    )
    Error(error) ->
      count_failure(state, analyzer, corpus_case, name, sql, error)
  }
}

fn count_failure(
  state: State,
  analyzer: Session,
  corpus_case: Case,
  name: String,
  sql: String,
  error: Error(AnalysisErrorCause),
) -> #(State, List(Analyzed), Session) {
  case rejected_by_postgres(error) {
    True -> #(
      update_stats(state, fn(stats) {
        Stats(..stats, rejected_by_postgres: stats.rejected_by_postgres + 1)
      }),
      [],
      analyzer,
    )
    False -> #(
      update_stats(state, fn(stats) {
        Stats(..stats, analysis_crashes: stats.analysis_crashes + 1)
      })
        |> add_finding(
          corpus_case.directory
          <> " "
          <> name
          <> ": the analysis crashed: "
          <> get_message(error)
          <> "\n  query: "
          <> sql,
        ),
      [],
      analyzer,
    )
  }
}

/// Whether the failure is an error that PostgreSQL itself sent, for
/// example for a query it rejects.
fn rejected_by_postgres(error: Error(AnalysisErrorCause)) -> Bool {
  case get_cause(error) {
    DatabaseError(cause) ->
      is_some(get_sql_state(map_cause(error, fn(_) { cause })))
    _ -> False
  }
}

fn count_analysis(state: State, analysis: Analysis) -> State {
  let columns = analysis.columns
  let table = filter(columns, fn(column) { column.origin == Table })
  let table_not_null = list.count(table, fn(column) { column.not_null })
  let optional =
    list.count(analysis.parameters, fn(parameter) { parameter.optional })
  let reasons =
    fold(columns, state.report.reasons, fn(reasons, column) {
      upsert(reasons, column_reason_to_string(column.reason), fn(count) {
        option.unwrap(count, 0) + 1
      })
    })
  let state = State(..state, report: Report(..state.report, reasons:))
  update_stats(state, fn(stats) {
    Stats(
      ..stats,
      analyzed: stats.analyzed + 1,
      columns: stats.columns + length(columns),
      table_columns: stats.table_columns + length(table),
      table_not_null: stats.table_not_null + table_not_null,
      table_option: stats.table_option + length(table) - table_not_null,
      computed: stats.computed + length(columns) - length(table),
      parameters: stats.parameters + length(analysis.parameters),
      optional_parameters: stats.optional_parameters + optional,
    )
  })
}

fn execute(
  state: State,
  corpus_case: Case,
  query: Analyzed,
  connection: Connection,
) -> State {
  case run_query(query, connection) {
    Error(error) -> count_timeout(state, error_code(error))
    Ok(rows) -> check_rows(state, corpus_case, query, rows)
  }
}

/// Runs the query inside a transaction that is rolled back. Each row gives
/// whether each of its columns is NULL.
fn run_query(
  query: Analyzed,
  connection: Connection,
) -> Result(List(List(Bool)), Error(PostgresError)) {
  in_rolled_back_transaction(connection, run: null_flags_of(query, _))
  |> flatten
}

fn null_flags_of(
  query: Analyzed,
  connection: Connection,
) -> Result(List(List(Bool)), Error(PostgresError)) {
  null_flags(
    query.sql,
    list.map(query.analysis.parameters, text_parameter),
    list.map(query.analysis.columns, column_type),
    connection,
  )
}

fn column_type(column: Column) -> Int {
  column.type_oid
}

fn text_parameter(parameter: Parameter) -> TextParameter {
  let value =
    key_find(parameter_values, parameter.type_oid)
    |> result.unwrap("1")
  TextParameter(type_oid: parameter.type_oid, value: Some(value))
}

/// A run that the statement timeout stopped is counted; a run that fails
/// for another reason is skipped, as in the proof of concept.
fn count_timeout(state: State, code: String) -> State {
  case code {
    "57014" ->
      update_stats(state, fn(stats) {
        Stats(..stats, timeouts: stats.timeouts + 1)
      })
    _ -> state
  }
}

fn error_code(error: Error(PostgresError)) -> String {
  get_sql_state(error)
  |> option.map(sql_state_to_string)
  |> option.unwrap("")
}

fn check_rows(
  state: State,
  corpus_case: Case,
  query: Analyzed,
  rows: List(List(Bool)),
) -> State {
  let state =
    update_stats(state, fn(stats) {
      Stats(
        ..stats,
        executions: stats.executions + 1,
        rows: stats.rows + length(rows),
      )
    })
  fold(rows, state, fn(state, row) { check_row(state, corpus_case, query, row) })
}

fn check_row(
  state: State,
  corpus_case: Case,
  query: Analyzed,
  row: List(Bool),
) -> State {
  let broken =
    zip(query.analysis.columns, row)
    |> find(is_null_in_not_null_column)
  case broken {
    Error(Nil) -> state
    Ok(#(column, _)) ->
      update_stats(state, fn(stats) { Stats(..stats, breaks: stats.breaks + 1) })
      |> add_finding(
        corpus_case.directory
        <> " "
        <> query.name
        <> ": '"
        <> column.name
        <> "' typed never NULL ("
        <> column_reason_to_string(column.reason)
        <> ") but NULL came back\n  query: "
        <> query.sql,
      )
  }
}

fn is_null_in_not_null_column(pair: #(Column, Bool)) -> Bool {
  let #(column, is_null) = pair
  is_null && column.not_null
}

/// Adds 1 to 4 random rows to every table; a row that PostgreSQL rejects
/// is left out.
fn fill(state: State, connection: Connection) -> State {
  let rows = text_rows(columns_sql, 8, connection) |> result.unwrap([])
  let tables = group_columns(rows)
  let #(count, generator) = between(state.random, 1, 4)
  let generator =
    fold(tables, generator, fn(generator, table) {
      let #(#(schema_name, table_name), columns) = table
      numbers(1, count)
      |> fold(generator, fn(generator, _) {
        let #(statement, generator) =
          insert_row(generator, schema_name, table_name, columns, connection)
        let _ = run_sql(statement, connection)
        generator
      })
    })
  State(..state, random: generator)
}

fn group_columns(
  rows: List(List(Option(String))),
) -> List(#(#(String, String), List(FillColumn))) {
  rows
  |> filter_map(fn(row) { get_grouped_row(row) })
  |> fold([], fn(tables, pair) {
    let #(key, column) = pair
    case key_find(tables, key) {
      Ok(columns) -> key_set(tables, key, append(columns, [column]))
      Error(Nil) -> append(tables, [#(key, [column])])
    }
  })
}

fn insert_row(
  generator: Random,
  schema_name: String,
  table_name: String,
  columns: List(FillColumn),
  connection: Connection,
) -> #(String, Random) {
  let #(pairs, generator) =
    columns
    |> filter(fn(column) { !column.generated })
    |> fold(#([], generator), fn(state, column) {
      let #(pairs, generator) = state
      let #(value, generator) = column_value(generator, column, connection)
      #([#(quote(column.name), value), ..pairs], generator)
    })
  let pairs = reverse(pairs)
  #(
    "insert into "
      <> quote(schema_name)
      <> "."
      <> quote(table_name)
      <> " ("
      <> join(list.map(pairs, fn(pair) { pair.0 }), ", ")
      <> ") values ("
      <> join(list.map(pairs, fn(pair) { pair.1 }), ", ")
      <> ")",
    generator,
  )
}

fn quote(name: String) -> String {
  "\"" <> replace(name, "\"", "\"\"") <> "\""
}

fn column_value(
  generator: Random,
  column: FillColumn,
  connection: Connection,
) -> #(String, Random) {
  let #(value, generator) = generate_typed_value(column, generator, connection)
  let #(null, generator) = chance(generator, 0.4)
  case is_generated_null(column, null) {
    True -> #("null", generator)
    False -> #(value, generator)
  }
}

fn enum_value(
  generator: Random,
  type_oid: String,
  connection: Connection,
) -> #(String, Random) {
  let labels =
    text_rows(
      "select enumlabel from pg_enum where enumtypid = " <> type_oid,
      1,
      connection,
    )
    |> result.unwrap([])
    |> filter_map(fn(row) {
      case row {
        [Some(label)] -> Ok("'" <> replace(label, "'", "''") <> "'")
        _ -> Error(Nil)
      }
    })
  choose(generator, labels, "null")
}

fn json_string(text: String) -> String {
  let escaped =
    text
    |> replace("\\", "\\\\")
    |> replace("\"", "\\\"")
    |> replace("\n", "\\n")
    |> replace("\r", "\\r")
    |> replace("\t", "\\t")
  "\"" <> escaped <> "\""
}

fn get_grouped_row(
  row: List(Option(String)),
) -> Result(#(#(String, String), FillColumn), Nil) {
  case list.map(row, option.unwrap(_, "")) {
    [
      table,
      name,
      type_name,
      not_null,
      type_kind,
      type_oid,
      schema_name,
      generated,
    ] ->
      Ok(#(
        #(schema_name, table),
        FillColumn(
          name:,
          type_name:,
          not_null: not_null == "true",
          type_kind:,
          type_oid:,
          generated: generated != "",
        ),
      ))
    _ -> Error(Nil)
  }
}

fn generate_typed_value(
  column: FillColumn,
  generator: Random,
  connection: Connection,
) -> #(String, Random) {
  case column.type_kind, starts_with(column.type_name, "_") {
    "e", _ -> enum_value(generator, column.type_oid, connection)
    _, True -> #("'{}'", generator)
    _, False ->
      choose(
        generator,
        key_find(column_values, column.type_name)
          |> result.unwrap(["null"]),
        "null",
      )
  }
}

fn is_generated_null(column: FillColumn, null: Bool) -> Bool {
  !column.not_null && null
}
