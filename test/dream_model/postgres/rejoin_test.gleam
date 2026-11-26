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
//// exact name at each place of the tree, and records what the case
//// covers (see `fixtures/line_breaks.classes`). The table of the token
//// kinds and of why a token of fixed width cannot fill a line is in
//// `node_dump_test`.

import dream_model/postgres/node.{
  type Node, Empty, IntegerList, NodeList, Record, Token, get_field, items, text,
}
import dream_model/postgres/node_dump.{readings}
import dream_model/postgres/tree.{type Captured, capture, tree_options}
import dream_model/postgres/wire.{
  type Connection, Config, close, describe, parse_url, simple_query,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe as describe_tests, it}
import fixtures/line_breaks.{classes, escaped}
import fixtures/servers.{default_database}
import fuzz/random.{numbers}
import gleam/bit_array.{byte_size, from_string}
import gleam/dict.{values}
import gleam/int.{to_string}
import gleam/io
import gleam/list.{
  contains, filter, filter_map, flat_map, fold, index_map, key_find, last, map,
  unique,
}
import gleam/string.{inspect, replace}

pub fn tests(version: Int) -> TestSuite {
  describe_tests(
    "line breaks of real queries",
    map(kinds(), kind_case(version, _)),
  )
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
    /// The bytes of the name as the node writer writes it at that place.
    written: fn(String, String) -> String,
    required: List(String),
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

/// A name whose string node, `("\(...\(a"`, is 78 bytes: after the space
/// before it, PostgreSQL's line holds the whole string and breaks the line
/// right after its closing quote, with no space in the line. The next
/// string `"b"` then has two readings at the break: a second name, or
/// the end of a name `...a""b`.
fn line_end_name() -> String {
  string.repeat("(", 37) <> "a"
}

fn quoted(name: String) -> String {
  "\"" <> replace(name, "\"", "\"\"") <> "\""
}

fn no_setup(_case: Int, _pad: String, _name: String) -> String {
  ""
}

fn word(_pad: String, name: String) -> String {
  escaped(name)
}

fn string_node(_pad: String, name: String) -> String {
  "\"" <> escaped(name) <> "\""
}

fn kinds() -> List(Kind) {
  let name_classes = [
    "a break inside the token", "longer than 78 bytes",
    "an escaped space at the break", "a backslash at the break",
    "a UTF-8 character split by the break", "starts at column 79",
  ]
  [
    Kind(
      "result column name",
      no_setup,
      fn(_, pad, name) {
        "select 1 as " <> quoted(pad) <> ", 2 as " <> quoted(name)
      },
      resnames,
      fn(pad, name) { [pad, name] },
      word,
      name_classes,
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
      string_node,
      name_classes,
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
      word,
      name_classes,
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
      word,
      name_classes,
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
      string_node,
      name_classes,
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
      string_node,
      name_classes,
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
      string_node,
      name_classes,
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
      fn(_, _) { "(\"" <> escaped(line_end_name()) <> "\"" },
      ["starts at column 79", "exactly 78 bytes"],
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
      fn(_, _) { "(\"" <> escaped(line_end_name()) <> "\"" },
      ["starts at column 79", "exactly 78 bytes"],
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
      word,
      ["a break inside the token", "longer than 78 bytes"],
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
      word,
      ["a break inside the token"],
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
      fn(pad, _) {
        "1." <> string.repeat("0", byte_size(from_string(pad)) + 70)
      },
      ["a break inside the token", "longer than 78 bytes"],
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

@external(erlang, "binary", "matches")
fn matches(subject: BitArray, pattern: BitArray) -> List(#(Int, Int))

/// The output of one case: a mismatch, the ambiguous line break, and the
/// classes that it covers.
type Outcome {
  Outcome(failure: List(String), ambiguous: List(String), covered: List(String))
}

fn run_case(
  connection: Connection,
  kind: Kind,
  case_: Int,
  pad: String,
  name: String,
) -> Outcome {
  let _ = case kind.setup(case_, pad, name) {
    "" -> Ok([])
    setup -> simple_query(connection, setup)
  }
  let sql = kind.sql(case_, pad, name)
  let label = kind.name <> " " <> to_string(case_) <> " " <> inspect(name)
  let covered = case describe(connection, sql) {
    Ok(description) ->
      filter_map(description.notices, fn(notice) {
        key_find(notice.fields, "D")
      })
      |> last
      |> result_to_list
      |> flat_map(fn(output) {
        let pattern = from_string(kind.written(pad, name))
        // The reading that holds the whole name: with two readings of a
        // break in the name, the other one holds it with a space in it.
        case
          filter(readings(output), fn(dump) { matches(dump, pattern) != [] })
        {
          [dump, ..] ->
            matches(dump, pattern)
            |> flat_map(fn(found) { classes(dump, found.0, found.1) })
          [] -> []
        }
      })
    Error(_) -> []
  }
  case capture(connection, sql) {
    Ok(captured) -> {
      let found = kind.found(captured)
      let expected = kind.expected(pad, name)
      case found == expected {
        True -> Outcome([], [], covered)
        False -> Outcome([label <> ": " <> inspect(found)], [], covered)
      }
    }
    Error(tree.AmbiguousLineBreak(token)) ->
      Outcome([], [label <> " at " <> token], covered)
    Error(error) -> Outcome([label <> ": " <> inspect(error)], [], covered)
  }
}

fn result_to_list(result: Result(a, Nil)) -> List(a) {
  case result {
    Ok(value) -> [value]
    Error(Nil) -> []
  }
}

fn kind_case(version: Int, kind: Kind) {
  it(kind.name <> " at and across every break position", fn() {
    // Act
    let connection = tree_connection(version)
    let outcome =
      flat_map(names_of(kind), fn(name) {
        map(numbers(1, 63), fn(size) { #(string.repeat("p", size), name) })
      })
      |> index_map(fn(entry, case_) {
        run_case(connection, kind, case_, entry.0, entry.1)
      })
      |> fold(Outcome([], [], []), fn(total, outcome) {
        Outcome(
          list.append(total.failure, outcome.failure),
          list.append(total.ambiguous, outcome.ambiguous),
          unique(list.append(total.covered, outcome.covered)),
        )
      })
    let _ = close(connection)
    let missing =
      filter(kind.required, fn(class) { !contains(outcome.covered, class) })
    let unexplained = outcome.ambiguous
    io.println(
      "rejoin "
      <> kind.name
      <> " on "
      <> to_string(version)
      <> ": "
      <> to_string(list.length(outcome.ambiguous))
      <> " of "
      <> to_string(list.length(names_of(kind)) * 63)
      <> " cases refused as ambiguous",
    )

    // Assert
    #(outcome.failure, unexplained, missing)
    |> should
    |> be_equal(#([], [], []))
    |> or_fail_with("Expected each exact name, each class")
  })
}
