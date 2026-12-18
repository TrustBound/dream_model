//// Tests for `dream_model/postgres/tree`.

import dream_model/postgres/node.{
  NotAnInteger, UnexpectedEnd, UnexpectedToken, node_name,
}
import dream_model/postgres/tree.{
  type TreeError, NoTreeNotice, QueryFailed, UnknownVersion, UnreadableLines,
  UnreadableTree, VersionNotTested, VersionTooOld, WrongQueryCount, capture,
  check_version, error_to_string, tree_options,
}
import dream_postgres/error.{get_sql_state}
import dream_postgres/sql_state.{sql_state_to_string}
import dream_test/matchers.{
  be_equal, be_error, contain_string, or_fail_with, should,
}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/servers
import fixtures/tree_schema.{with_tree_schema}
import gleam/option
import gleam/result.{map, map_error, replace}
import gleam/string.{inspect, repeat}

pub fn tests(version: Int) -> TestSuite {
  describe("dream_model/postgres/tree", [
    check_version_tests(),
    capture_tests(version),
    error_to_string_tests(),
  ])
}

fn version_case(text: String, expected: Result(Int, TreeError)) {
  it("check_version reads " <> inspect(text), fn() {
    // Arrange
    let server_version = text

    // Act
    let checked = check_version(server_version)

    // Assert
    checked
    |> should
    |> be_equal(expected)
    |> or_fail_with("Expected the version check of " <> text)
  })
}

fn check_version_tests() {
  group("check_version", [
    version_case("16.16", Ok(16)),
    version_case("19beta1", Ok(19)),
    version_case("15.20", Error(VersionTooOld("15.20"))),
    version_case("20.0", Error(VersionNotTested("20.0"))),
    version_case("devel", Error(UnknownVersion("devel"))),
  ])
}

fn capture_case(
  name: String,
  version: Int,
  setup: String,
  sql: String,
  expected: Result(String, String),
) {
  it(name, fn() {
    // Act
    let captured =
      with_tree_schema(version, setup, fn(tree_connection, catalog_connection) {
        capture(tree_connection, catalog_connection, sql)
      })

    // Assert
    captured
    |> map(fn(captured) { node_name(captured.query) })
    |> map_error(error_label)
    |> should
    |> be_equal(expected)
    |> or_fail_with("Expected the capture result")
  })
}

/// The name of a tree error, with only the SQLSTATE of a server error, so
/// the test does not depend on the text that PostgreSQL reports.
fn error_label(error: TreeError) -> String {
  case error {
    QueryFailed(failure) ->
      "QueryFailed "
      <> option.map(get_sql_state(failure), sql_state_to_string)
      |> option.unwrap("")
    other -> inspect(other)
  }
}

fn capture_tests(version: Int) {
  group("capture", [
    capture_case(
      "returns the query that returns the result",
      version,
      "select 1",
      "select 1 as a",
      Ok("QUERY"),
    ),
    it("skips the other notices", fn() {
      // Arrange
      let connections =
        servers.tree_connections(
          version,
          tree_options <> " -c debug_print_parse=on",
        )

      // Act
      let captured = capture(connections.0, connections.1, "select 1 as a")
      servers.close_tree_connections(connections)

      // Assert
      captured
      |> map(fn(captured) { node_name(captured.query) })
      |> map_error(error_label)
      |> should
      |> be_equal(Ok("QUERY"))
      |> or_fail_with("Expected the query, after the parse tree notice")
    }),
    it("describes a statement that PostgreSQL refuses with its message", fn() {
      // Act
      let captured =
        with_tree_schema(version, "", fn(tree_connection, catalog_connection) {
          capture(tree_connection, catalog_connection, "select nope")
        })

      // Assert
      captured
      |> map_error(error_to_string)
      |> should
      |> be_error()
      |> contain_string("column \"nope\" does not exist")
      |> or_fail_with("Expected PostgreSQL's message in the text")
    }),
    capture_case(
      "returns QueryFailed when PostgreSQL rejects the statement",
      version,
      "select 1",
      "select nope",
      Error("QueryFailed 42703"),
    ),
    capture_case(
      "reads a name of 80 bytes with its escapes",
      version,
      "select 1",
      "select 1 as \"" <> repeat("(", 40) <> "\"",
      Ok("QUERY"),
    ),
    capture_case(
      "returns WrongQueryCount when a rule leaves no query",
      version,
      "create table quiet (a int); create rule quiet_nothing as on insert to quiet do instead nothing",
      "insert into quiet values (1)",
      Error("WrongQueryCount(0, 0)"),
    ),
    it("returns NoTreeNotice on a connection without the tree options", fn() {
      // Arrange
      let connections = servers.tree_connections(version, "")

      // Act
      let captured = capture(connections.0, connections.1, "select 1")
      servers.close_tree_connections(connections)

      // Assert
      captured
      |> replace(Nil)
      |> should
      |> be_equal(Error(NoTreeNotice))
      |> or_fail_with("Expected NoTreeNotice")
    }),
  ])
}

fn text_case(error: TreeError, expected: String) {
  it("describes " <> inspect(error), fn() {
    // Arrange
    let value = error

    // Act
    let text = error_to_string(value)

    // Assert
    text
    |> should
    |> be_equal(expected)
    |> or_fail_with("Expected the message")
  })
}

fn error_to_string_tests() {
  group("error_to_string", [
    text_case(
      VersionTooOld("15.20"),
      "PostgreSQL 15.20 is not supported: dream_model needs PostgreSQL 16 or newer, because older versions do not record which columns an outer join can make NULL",
    ),
    text_case(
      VersionNotTested("20.0"),
      "PostgreSQL 20.0 is not supported yet: dream_model is tested on PostgreSQL 16 to 19, and it reads PostgreSQL's analyzed query, whose form can change in each major version",
    ),
    text_case(
      UnknownVersion("devel"),
      "cannot read the PostgreSQL version from \"devel\"",
    ),
    text_case(
      NoTreeNotice,
      "PostgreSQL sent no analyzed query; the connection must use the options -c debug_print_rewritten=on -c debug_pretty_print=on -c client_min_messages=log",
    ),
    text_case(
      UnreadableLines,
      "cannot read PostgreSQL's analyzed query: its lines are not lines that PostgreSQL's pretty_format_node_dump writes",
    ),
    text_case(
      UnreadableTree(UnexpectedEnd),
      "cannot read PostgreSQL's analyzed query: the node text ends too early",
    ),
    text_case(
      UnreadableTree(UnexpectedToken(")")),
      "cannot read PostgreSQL's analyzed query: unexpected token ) in the node text",
    ),
    text_case(
      UnreadableTree(NotAnInteger("x")),
      "cannot read PostgreSQL's analyzed query: x in a list of numbers is not a number",
    ),
    text_case(
      WrongQueryCount(2, 0),
      "rewriting gave 2 queries, and 0 of them return the result; dream_model needs exactly one (rules can cause this)",
    ),
  ])
}
