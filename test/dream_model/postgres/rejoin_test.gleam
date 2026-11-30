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
//// next to a break) and quotes. A case checks that `capture` gives the
//// exact name at each place of the tree.

import dream_model/postgres/node.{
  type Node, Empty, IntegerList, NodeList, Record, Token, get_field, items, text,
}
import dream_model/postgres/tree.{type Captured, capture, tree_options}
import dream_model/postgres/wire.{
  type Connection, Config, close, parse_url, simple_query,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/servers.{default_database}
import fuzz/random.{numbers}
import gleam/bit_array.{byte_size, from_string}
import gleam/dict.{values}
import gleam/int.{to_string}
import gleam/list.{filter, filter_map, flat_map, index_map, map}
import gleam/string.{inspect, replace}

pub fn tests(version: Int) -> TestSuite {
  describe("line breaks of real queries", map(kinds(), kind_case(version, _)))
}

/// A kind of place in the tree: the query for a pad and a name, and the
/// names at that place in the captured tree.
type Kind {
  Kind(
    name: String,
    setup: fn(Int, String, String) -> String,
    sql: fn(Int, String, String) -> String,
    found: fn(Captured) -> List(String),
    expected: fn(String, String) -> List(String),
    /// False when the query does not use the name: the case then runs once
    /// for each pad.
    uses_name: Bool,
  )
}

fn names_of(kind: Kind) -> List(String) {
  case kind.uses_name {
    True -> names()
    False -> [""]
  }
}

fn names() -> List(String) {
  [
    string.repeat("n", 63),
    string.repeat("(", 63),
    string.repeat("a b", 21),
    string.repeat("\\", 63),
    string.repeat("é", 31),
    string.repeat("x\ty\n", 15),
    string.repeat("a\"", 31),
    string.repeat("é(", 21),
    "a" <> string.repeat("é(", 20),
    "aa" <> string.repeat("é(", 20),
    "aaa" <> string.repeat("é(", 20),
  ]
}

/// A name whose string node, `("\(...\(a"`, is 78 bytes: a whole line.
fn line_end_name() -> String {
  string.repeat("(", 37) <> "a"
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
      resnames,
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
      fn(captured) {
        list.append(resnames(captured), first_colnames(captured.query))
      },
      fn(pad, name) { [pad, name, pad, name] },
      True,
    ),
    Kind(
      "alias of a subquery",
      no_setup,
      fn(_, pad, name) {
        "select 1 as " <> quoted(pad) <> " from (select 1) as " <> quoted(name)
      },
      fn(captured) {
        list.append(resnames(captured), aliasnames(captured.query))
      },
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
      fn(captured) { list.append(resnames(captured), ctenames(captured.query)) },
      fn(pad, name) { [pad, name] },
      True,
    ),
    Kind(
      "column of a table (catalog names)",
      fn(case_, pad, name) {
        "create temporary table if not exists t"
        <> to_string(case_)
        <> " ("
        <> quoted(pad)
        <> " int, "
        <> quoted(name)
        <> " int)"
      },
      fn(case_, _, _) { "select * from t" <> to_string(case_) },
      fn(captured) {
        list.append(resnames(captured), first_colnames(captured.query))
      },
      fn(pad, name) { [pad, name, pad, name] },
      True,
    ),
    Kind(
      "column of a table that is not in the result (catalog names)",
      fn(case_, pad, name) {
        "create temporary table if not exists w"
        <> to_string(case_)
        <> " ("
        <> quoted(pad)
        <> " int, "
        <> quoted(name)
        <> " int)"
      },
      fn(case_, _, _) { "select 1 as one from w" <> to_string(case_) },
      fn(captured) { first_colnames(captured.query) },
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
      fn(captured) { first_colnames(captured.query) },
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
      fn(captured) { first_colnames(captured.query) },
      fn(_, _) { [line_end_name(), "b"] },
      False,
    ),
    Kind(
      "two table columns, the first one ending at a line end",
      fn(case_, _, _) {
        "create temporary table if not exists v"
        <> to_string(case_)
        <> " ("
        <> quoted(line_end_name())
        <> " int, b int)"
      },
      fn(case_, pad, _) {
        "select 1 as " <> quoted(pad) <> " from v" <> to_string(case_)
      },
      fn(captured) { first_colnames(captured.query) },
      fn(_, _) { [line_end_name(), "b"] },
      False,
    ),
    Kind(
      "deep nesting (closing parentheses and braces)",
      no_setup,
      fn(case_, _, name) {
        let depth = case_ % 90 + 1
        "select "
        <> string.repeat("abs(", depth)
        <> "1"
        <> string.repeat(")", depth)
        <> " as "
        <> quoted(name)
      },
      resnames,
      fn(_, name) { [name] },
      True,
    ),
    Kind(
      "long string constant (datum bytes)",
      no_setup,
      fn(case_, pad, name) {
        "select '"
        <> string.repeat(pad <> "-", case_ % 5 + 1)
        <> "'::text as "
        <> quoted(name)
      },
      resnames,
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
        <> string.repeat("0", byte_size(from_string(pad)) + 70)
        <> ")"
      },
      fn(captured) { long_tokens(captured.query) },
      fn(pad, _) {
        ["1." <> string.repeat("0", byte_size(from_string(pad)) + 70)]
      },
      True,
    ),
  ]
}

/// The result column names of the main query.
fn resnames(captured: Captured) -> List(String) {
  items(get_field(captured.query, "targetList"))
  |> filter(fn(entry) { text(get_field(entry, "resjunk")) == "false" })
  |> map(fn(entry) { text(get_field(entry, "resname")) })
}

fn range_entries(query: Node) -> List(Node) {
  items(get_field(query, "rtable"))
}

fn first_colnames(query: Node) -> List(String) {
  case range_entries(query) {
    [entry, ..] ->
      map(items(get_field(get_field(entry, "eref"), "colnames")), text)
    [] -> []
  }
}

fn aliasnames(query: Node) -> List(String) {
  filter_map(range_entries(query), fn(entry) {
    case get_field(entry, "alias") {
      Empty -> Error(Nil)
      alias -> Ok(text(get_field(alias, "aliasname")))
    }
  })
}

fn ctenames(query: Node) -> List(String) {
  map(items(get_field(query, "cteList")), fn(cte) {
    text(get_field(cte, "ctename"))
  })
}

/// The tokens of 70 bytes or more, at every depth.
fn long_tokens(tree: Node) -> List(String) {
  case tree {
    Token(value) ->
      case byte_size(from_string(value)) >= 70 {
        True -> [value]
        False -> []
      }
    Record(fields:, ..) -> flat_map(values(fields), long_tokens)
    NodeList(nodes) -> flat_map(nodes, long_tokens)
    IntegerList(..) | Empty -> []
  }
}

fn tree_connection(version: Int) -> Connection {
  let assert Ok(config) = parse_url(servers.url(version, default_database))
  let assert Ok(connection) =
    wire.connect(Config(..config, options: tree_options))
  connection
}

/// The mismatch of one case, if any.
fn run_case(
  connection: Connection,
  kind: Kind,
  case_: Int,
  pad: String,
  name: String,
) -> List(String) {
  let _ = case kind.setup(case_, pad, name) {
    "" -> Ok([])
    setup -> simple_query(connection, setup)
  }
  let sql = kind.sql(case_, pad, name)
  let label = kind.name <> " " <> to_string(case_) <> " " <> inspect(name)
  case capture(connection, sql) {
    Ok(captured) -> {
      let found = kind.found(captured)
      case found == kind.expected(pad, name) {
        True -> []
        False -> [label <> ": " <> inspect(found)]
      }
    }
    Error(error) -> [label <> ": " <> inspect(error)]
  }
}

fn kind_case(version: Int, kind: Kind) {
  it(kind.name <> " at and across every break position", fn() {
    // Act
    let connection = tree_connection(version)
    let failures =
      flat_map(names_of(kind), fn(name) {
        map(numbers(1, 63), fn(size) { #(string.repeat("p", size), name) })
      })
      |> index_map(fn(entry, case_) {
        run_case(connection, kind, case_, entry.0, entry.1)
      })
      |> list.flatten
    let _ = close(connection)

    // Assert
    failures
    |> should
    |> be_equal([])
    |> or_fail_with("Expected each exact name")
  })
}
