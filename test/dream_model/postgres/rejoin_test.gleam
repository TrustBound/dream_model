//// The line breaks of PostgreSQL's analyzed query for real queries, on
//// each server: names, string nodes, aliases, CTE names, table columns,
//// deep nesting, long string constants and the raw tokens of a utility
//// statement, at and across every break position.
////
//// Each case sends a query whose name is after a pad of 1 to 63 bytes, so
//// the name moves across the columns of the lines. Each name is one of the
//// names below: 63 bytes, 63 parentheses (126 bytes with escapes), spaces
//// (an escaped space at a break), backslashes, UTF-8 characters (a
//// character split by a break), tabs and newlines (a newline of a name
//// next to a break) and quotes. Check result names, the exact tokens in
//// the encoding request and the original notice bytes.

import dream_errors.{type Error, get_message}
import dream_model/explanation.{type Session, load_explanation}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection}
import dream_postgres/query.{run_sql}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/pretty_format.{pretty_format}
import fixtures/tree_schema.{with_tree_schema}
import fixtures/tree_server.{type Server, observation}
import fuzz/random.{numbers}
import gleam/bit_array.{byte_size, from_string}
import gleam/int.{to_string}
import gleam/list.{drop, flat_map, flatten, index_map, map, take}
import gleam/string.{contains, inspect, join, repeat, replace}

type Location {
  Output
  ColumnNames
  Alias
  Cte
  OutputAndNames
  Literal
}

/// A kind of place in the tree: the query for a pad and a name, and the
/// names at that place in the captured tree.
type Kind {
  Kind(
    name: String,
    setup: fn(Int, String, String) -> String,
    sql: fn(Int, String, String) -> String,
    location: Location,
    expected: fn(String, String) -> List(String),
    /// False when the query does not use the name: the case then runs once
    /// for each pad.
    uses_name: Bool,
  )
}

pub fn tests(version: Int) -> TestSuite {
  describe("line breaks of real queries", map(kinds(), kind_case(version, _)))
}

fn names_of(kind: Kind) -> List(String) {
  case kind.uses_name {
    True -> names()
    False -> [""]
  }
}

fn names() -> List(String) {
  [
    repeat("n", 63),
    repeat("(", 63),
    repeat("a b", 21),
    repeat("\\", 63),
    repeat("é", 31),
    repeat("x\ty\n", 15),
    repeat("a\"", 31),
    repeat("é(", 21),
    "a" <> repeat("é(", 20),
    "aa" <> repeat("é(", 20),
    "aaa" <> repeat("é(", 20),
  ]
}

/// A name whose string node, `("\(...\(a"`, is 78 bytes: a whole line.
fn line_end_name() -> String {
  repeat("(", 37) <> "a"
}

fn quoted(name: String) -> String {
  "\"" <> replace(name, "\"", "\"\"") <> "\""
}

fn no_setup(_case: Int, _pad: String, _name: String) -> String {
  ""
}

fn kinds() -> List(Kind) {
  [
    Kind(
      "result column name",
      no_setup,
      fn(_, pad, name) {
        "select 1 as " <> quoted(pad) <> ", 2 as " <> quoted(name)
      },
      Output,
      fn(pad, name) { [pad, name] },
      True,
    ),
    Kind(
      "column alias of a subquery (string nodes)",
      no_setup,
      fn(_, pad, name) {
        "select * from (select 1, 2) as s("
        <> quoted(pad)
        <> ", "
        <> quoted(name)
        <> ")"
      },
      OutputAndNames,
      fn(pad, name) { [pad, name, pad, name] },
      True,
    ),
    Kind(
      "alias of a subquery",
      no_setup,
      fn(_, pad, name) {
        "select 1 as " <> quoted(pad) <> " from (select 1) as " <> quoted(name)
      },
      Alias,
      fn(pad, name) { [pad, name] },
      True,
    ),
    Kind(
      "name of a CTE",
      no_setup,
      fn(_, pad, name) {
        "with "
        <> quoted(name)
        <> " as (select 1 as "
        <> quoted(pad)
        <> ") select * from "
        <> quoted(name)
      },
      Cte,
      fn(pad, name) { [pad, name] },
      True,
    ),
    Kind(
      "column of a table (catalog names)",
      fn(case_, pad, name) {
        "create table if not exists t"
        <> to_string(case_)
        <> " ("
        <> quoted(pad)
        <> " int, "
        <> quoted(name)
        <> " int)"
      },
      fn(case_, _, _) { "select * from t" <> to_string(case_) },
      OutputAndNames,
      fn(pad, name) { [pad, name, pad, name] },
      True,
    ),
    Kind(
      "column of a table that is not in the result (catalog names)",
      fn(case_, pad, name) {
        "create table if not exists w"
        <> to_string(case_)
        <> " ("
        <> quoted(pad)
        <> " int, "
        <> quoted(name)
        <> " int)"
      },
      fn(case_, _, _) { "select 1 as one from w" <> to_string(case_) },
      ColumnNames,
      fn(pad, name) { [pad, name] },
      True,
    ),
    Kind(
      "column alias of a subquery that is not in the result (string nodes)",
      no_setup,
      fn(_, pad, name) {
        "select 1 as one from (select 1, 2, 3) as s(\"a\", "
        <> quoted(name)
        <> ", "
        <> quoted(pad)
        <> ")"
      },
      ColumnNames,
      fn(pad, name) { ["a", name, pad] },
      True,
    ),
    Kind(
      "two column aliases, the first one ending at a line end",
      no_setup,
      fn(_, pad, _) {
        "select 1 as "
        <> quoted(pad)
        <> " from (select 1, 2) as s("
        <> quoted(line_end_name())
        <> ", \"b\")"
      },
      ColumnNames,
      fn(_, _) { [line_end_name(), "b"] },
      False,
    ),
    Kind(
      "two table columns, the first one ending at a line end",
      fn(case_, _, _) {
        "create table if not exists v"
        <> to_string(case_)
        <> " ("
        <> quoted(line_end_name())
        <> " int, b int)"
      },
      fn(case_, pad, _) {
        "select 1 as " <> quoted(pad) <> " from v" <> to_string(case_)
      },
      ColumnNames,
      fn(_, _) { [line_end_name(), "b"] },
      False,
    ),
    Kind(
      "deep nesting (closing parentheses and braces)",
      no_setup,
      fn(case_, _, name) {
        let depth = case_ % 90 + 1
        "select "
        <> repeat("abs(", depth)
        <> "1"
        <> repeat(")", depth)
        <> " as "
        <> quoted(name)
      },
      Output,
      fn(_, name) { [name] },
      True,
    ),
    Kind(
      "long string constant (datum bytes)",
      no_setup,
      fn(case_, pad, name) {
        "select '"
        <> repeat(pad <> "-", case_ % 5 + 1)
        <> "'::text as "
        <> quoted(name)
      },
      Output,
      fn(_, name) { [name] },
      True,
    ),
    Kind(
      "numeric literal of a utility statement (raw token)",
      no_setup,
      fn(case_, pad, _) {
        "create table if not exists u"
        <> to_string(case_)
        <> " (a numeric default 1."
        <> repeat("0", byte_size(from_string(pad)) + 70)
        <> ")"
      },
      Literal,
      fn(pad, _) { ["1." <> repeat("0", byte_size(from_string(pad)) + 70)] },
      True,
    ),
  ]
}

/// These are the escapes in PostgreSQL outToken for this fixed input
/// alphabet. The conversion request must also reproduce the original notice.
fn escape_name(name: String) -> String {
  name
  |> replace("\\", "\\\\")
  |> replace("(", "\\(")
  |> replace(" ", "\\ ")
  |> replace("\t", "\\\t")
  |> replace("\n", "\\\n")
}

fn quote_name(name: String) -> String {
  "\"" <> escape_name(name) <> "\""
}

fn has_names(request: String, names: List(String)) -> Bool {
  contains(request, ":colnames (" <> join(map(names, quote_name), " ") <> ")")
}

fn matches_query(
  location: Location,
  outputs: List(String),
  expected: List(String),
  request: String,
) -> Bool {
  case location, expected {
    Output, _ -> outputs == expected
    ColumnNames, _ -> has_names(request, expected)
    OutputAndNames, _ ->
      outputs == take(expected, 2) && has_names(request, drop(expected, 2))
    Alias, [pad, name] ->
      outputs == [pad]
      && contains(request, ":aliasname " <> escape_name(name) <> " ")
    Cte, [pad, name] ->
      outputs == [pad]
      && contains(request, ":ctename " <> escape_name(name) <> " ")
    Literal, [number] ->
      outputs == [] && contains(request, " " <> number <> " ")
    _, _ -> False
  }
}

/// The mismatch of one case, if any.
fn run_case(
  session: Session,
  server: Server,
  kind: Kind,
  case_: Int,
  pad: String,
  name: String,
  catalog_connection: Connection,
) -> List(String) {
  let assert Ok(Nil) =
    run_case_setup(kind, case_, pad, name, catalog_connection)
  let sql = kind.sql(case_, pad, name)
  let label = kind.name <> " " <> to_string(case_) <> " " <> inspect(name)
  case load_explanation(sql, session) {
    Ok(#(analysis, _)) -> {
      let #(lines, raw) = observation(server)
      let assert Ok(request) = bit_array.to_string(raw)
      let outputs = map(analysis.columns, fn(c) { c.name })
      let exact =
        matches_query(kind.location, outputs, kind.expected(pad, name), request)
      check_result(label, outputs, exact, pretty_format(raw) == lines)
    }
    Error(error) -> [label <> ": " <> get_message(error)]
  }
}

fn kind_case(version: Int, kind: Kind) {
  it(kind.name <> " at and across every break position", fn() {
    // Act
    let failures =
      with_tree_schema(version, "", fn(session, catalog_connection, server) {
        flat_map(names_of(kind), fn(name) {
          map(numbers(1, 63), fn(size) { #(repeat("p", size), name) })
        })
        |> index_map(fn(entry, case_) {
          run_case(
            session,
            server,
            kind,
            case_,
            entry.0,
            entry.1,
            catalog_connection,
          )
        })
        |> flatten
      })

    // Assert
    failures
    |> should
    |> be_equal([])
    |> or_fail_with("Expected each exact name")
  })
}

fn run_case_setup(
  kind: Kind,
  case_: Int,
  pad: String,
  name: String,
  catalog_connection: Connection,
) -> Result(Nil, Error(PostgresError)) {
  case kind.setup(case_, pad, name) {
    "" -> Ok(Nil)
    setup -> run_sql(setup, catalog_connection)
  }
}

fn check_result(
  label: String,
  outputs: List(String),
  exact: Bool,
  equal: Bool,
) -> List(String) {
  case exact, equal {
    True, True -> []
    _, _ -> [
      label
      <> " outputs "
      <> inspect(outputs)
      <> " exact "
      <> inspect(exact)
      <> " reformat "
      <> inspect(equal),
    ]
  }
}
