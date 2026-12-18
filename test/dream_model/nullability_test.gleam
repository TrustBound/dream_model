//// Tests for `dream_model/nullability`: connecting, the refusals, the
//// messages and the row check. The attack tests check `analyze`.

import dream_model/nullability.{
  type AnalysisError, BrokenPromise, Column, ColumnCountMismatch,
  HintNamesTableColumn, HintNamesUnknownColumn, HintNotNeeded, HintsRefused,
  TreeFailed, broken_promise_to_string, check_row, error_to_string,
}
import dream_model/nullability/reason.{
  ColumnAllowsNull, Computed, CountAggregate, NotNullHint, NotNullInSchema,
  Table,
}
import dream_model/postgres/tree.{UnreadableLines, VersionTooOld}
import dream_postgres/codec
import dream_postgres/query.{one, query}
import dream_postgres/row.{single}
import dream_test/matchers.{be_equal, be_error, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/servers.{default_database}
import gleam/option.{None, Some}
import gleam/result.{map_error, replace}
import gleam/string.{inspect}

pub fn tests(version: Int) -> TestSuite {
  describe("dream_model/nullability", [
    connect_tests(version),
    check_row_tests(),
    error_to_string_tests(),
  ])
}

fn connect_tests(version: Int) {
  group("connect", [
    it("returns the version of the server", fn() {
      // Arrange
      let url = servers.url(version, default_database)

      // Act
      let assert Ok(analyzer) = nullability.connect(url)
      let connected = nullability.version(analyzer)
      nullability.close(analyzer)

      // Assert
      connected
      |> should
      |> be_equal(version)
      |> or_fail_with("Expected the server version")
    }),
    it("refuses PostgreSQL 15", fn() {
      // Arrange
      let admin = servers.connect(15, default_database)
      let assert Ok(server_version) =
        query("SELECT current_setting('server_version')")
        |> one(single(codec.text), admin)
      servers.close(admin)

      // Act
      let connected = nullability.connect(servers.url(15, default_database))

      // Assert
      connected
      |> replace(Nil)
      |> should
      |> be_equal(Error(TreeFailed(VersionTooOld(server_version))))
      |> or_fail_with("Expected PostgreSQL 15 to be refused")
    }),
    it("says why a URL that cannot be used is refused", fn() {
      // Act
      let connected = nullability.connect("http://example.com")

      // Assert
      connected
      |> replace(Nil)
      |> map_error(error_to_string)
      |> should
      |> be_error()
      |> be_equal(
        "invalid: the config is not valid: the database URL is not valid: the scheme http is not postgres or postgresql",
      )
      |> or_fail_with("Expected the URL to be refused")
    }),
    it("says that a server that is not reachable is not reachable", fn() {
      // Act
      let connected =
        nullability.connect("postgresql://u:p@127.0.0.1:1/d?sslmode=disable")

      // Assert
      connected
      |> replace(Nil)
      |> map_error(error_to_string)
      |> should
      |> be_error()
      |> be_equal(
        "unavailable: dream_model.server_version: 127.0.0.1:1 refused the connection",
      )
      |> or_fail_with("Expected the connection to fail")
    }),
  ])
}

fn hinted_column() -> nullability.Column {
  Column("n", 23, True, Computed, NotNullHint)
}

fn check_row_tests() {
  group("check_row", [
    it("returns BrokenPromise for NULL in a hinted column", fn() {
      // Arrange
      let columns = [
        Column("a", 23, False, Table, ColumnAllowsNull),
        hinted_column(),
      ]

      // Act
      let checked = check_row(columns, "newest", [None, None])

      // Assert
      checked
      |> should
      |> be_equal(Error(BrokenPromise("newest", "n")))
      |> or_fail_with("Expected the broken promise")
    }),
    it("accepts NULL in a column without a hint", fn() {
      // Arrange
      let columns = [
        Column("a", 23, False, Table, ColumnAllowsNull),
        hinted_column(),
      ]

      // Act
      let checked = check_row(columns, "newest", [None, Some("1")])

      // Assert
      checked
      |> should
      |> be_equal(Ok(Nil))
      |> or_fail_with("Expected the row to pass")
    }),
    it("broken_promise_to_string names the query and the column", fn() {
      // Arrange
      let promise = BrokenPromise("newest", "n")

      // Act
      let text = broken_promise_to_string(promise)

      // Assert
      text
      |> should
      |> be_equal(
        "newest: the SQL file promised 'n' is never NULL, and PostgreSQL returned NULL",
      )
      |> or_fail_with("Expected the promise message")
    }),
  ])
}

fn text_case(error: AnalysisError, expected: String) {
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
      TreeFailed(UnreadableLines),
      "cannot read PostgreSQL's analyzed query: its lines are not lines that PostgreSQL's pretty_format_node_dump writes",
    ),
    text_case(
      ColumnCountMismatch(1, 2),
      "the analyzed query has 1 result columns, and Describe reported 2",
    ),
    text_case(
      HintsRefused([
        HintNamesTableColumn("email", NotNullInSchema),
        HintNotNeeded("n", CountAggregate),
        HintNamesUnknownColumn("nope"),
      ]),
      "hint 'not null: email' names a table column; the schema decides it (NOT NULL in schema); hint 'not null: n' is not needed: the column is never NULL by rule (count(...) never returns NULL); remove the hint; hint names 'nope', which is not a result column",
    ),
  ])
}
