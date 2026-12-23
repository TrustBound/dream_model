//// Check version negotiation, PostgreSQL failures and statement selection
//// through the SQL explanation interface and a loopback endpoint.

import dream_errors.{type Error, get_cause, get_message, map_cause}
import dream_model/explanation.{
  type AnalysisErrorCause, DatabaseError, IncompleteQueryNotice,
  InvalidQueryInteger, MalformedQueryNotice, MissingQueryNotice,
  QueryCountMismatch, ServerTooNew, ServerTooOld, UnexpectedQueryToken,
  UnreadableVersion, load_explanation,
}
import dream_postgres/error.{get_sql_state}
import dream_postgres/sql_state.{sql_state_to_string}
import dream_test/matchers.{
  be_equal, be_error, contain_string, or_fail_with, should,
}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/project.{Problem, Project, run_project_at}
import fixtures/servers.{default_database}
import fixtures/statement.{receive_response}
import fixtures/tree_schema.{with_tree_schema}
import fixtures/tree_server.{
  type Reply, ExtraNotice, IncompleteNotice, ReplaceConversion, ReplaceNotice,
  Version, WithoutNotice, with_endpoint,
}
import gleam/option.{unwrap}
import gleam/result.{map, map_error}
import gleam/string.{inspect, repeat}

pub fn tests(version: Int) -> TestSuite {
  describe("PostgreSQL explanations", [
    check_version_tests(version),
    capture_tests(version),
    failure_tests(version),
  ])
}

fn version_case(
  version: Int,
  text: String,
  expected: Result(Int, AnalysisErrorCause),
) {
  it(
    "reports the server version or the reason for refusing " <> inspect(text),
    fn() {
      // Arrange
      let reply = Version(text)
      // Act
      let checked = receive_response(version, "select 1 as id", reply).result
      // Assert
      checked
      |> map(fn(analysis) { analysis.postgres_version })
      |> map_error(get_cause)
      |> should
      |> be_equal(expected)
      |> or_fail_with("Expected the version check of " <> text)
    },
  )
}

fn check_version_tests(version: Int) {
  group("check_version", [
    version_case(version, "16.16", Ok(16)),
    version_case(version, "19beta1", Ok(19)),
    version_case(version, "15.20", Error(ServerTooOld("15.20"))),
    version_case(version, "20.0", Error(ServerTooNew("20.0"))),
    version_case(version, "devel", Error(UnreadableVersion("devel"))),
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
      with_tree_schema(version, setup, fn(session, _, _) {
        load_explanation(sql, session)
      })
    // Assert
    captured
    |> map(fn(pair) {
      let assert [column] = pair.0.columns
      column.name
    })
    |> map_error(error_label)
    |> should
    |> be_equal(expected)
    |> or_fail_with("Expected the result column or server error")
  })
}

fn error_label(error: Error(AnalysisErrorCause)) -> String {
  case get_cause(error) {
    DatabaseError(cause) -> {
      let failure = map_cause(error, fn(_) { cause })
      "QueryFailed "
      <> option.map(get_sql_state(failure), sql_state_to_string) |> unwrap("")
    }
    _ -> get_message(error)
  }
}

fn capture_tests(version: Int) {
  group("capture", [
    it("reports a malformed server notice at the SQL statement line", fn() {
      // Arrange
      let app =
        Project(version, "app/models/probe", [
          #("find.sql", "-- returns: one\nselect 1 as id"),
        ])
      // Act
      let result =
        with_endpoint(
          version,
          default_database,
          "",
          IncompleteNotice,
          fn(url, _) { run_project_at([app], "app/models/probe.gleam", url) },
        )
      // Assert
      result
      |> should
      |> be_equal(
        Error([
          Problem(
            "src/app/models/probe/find.sql",
            2,
            "failed: the server broke the protocol: message type 78 has no field 86",
          ),
        ]),
      )
      |> or_fail_with(
        "Expected the driver failure with the file and statement line",
      )
    }),
    capture_case(
      "returns the query that returns the result",
      version,
      "select 1",
      "select 1 as a",
      Ok("a"),
    ),
    it("skips the other notices", fn() {
      // Arrange
      let sql = "select 1 as a"
      // Act
      let captured = receive_response(version, sql, ExtraNotice).result
      // Assert
      captured
      |> map(fn(info) {
        let assert [column] = info.columns
        column.name
      })
      |> should
      |> be_equal(Ok("a"))
      |> or_fail_with("Expected the column after the other notice")
    }),
    it("describes a statement that PostgreSQL refuses with its message", fn() {
      // Act
      let captured =
        with_tree_schema(version, "", fn(session, _, _) {
          load_explanation("select nope", session)
        })
      // Assert
      captured
      |> map_error(get_message)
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
      Ok(repeat("(", 40)),
    ),
    capture_case(
      "returns WrongQueryCount when a rule leaves no query",
      version,
      "create table quiet (a int); create rule quiet_nothing as on insert to quiet do instead nothing",
      "insert into quiet values (1)",
      Error(
        "rewriting gave 0 queries, and 0 of them return the result; dream_model needs exactly one (rules can cause this)",
      ),
    ),

    it("rejects a result without a tree notice", fn() {
      // Arrange
      let sql = "select 1"
      // Act
      let captured = receive_response(version, sql, WithoutNotice).result
      // Assert
      captured
      |> map_error(get_cause)
      |> should
      |> be_error()
      |> be_equal(MissingQueryNotice)
      |> or_fail_with("Expected a missing notice to fail")
    }),
  ])
}

fn failure_case(
  version: Int,
  reply: Reply,
  cause: AnalysisErrorCause,
  message: String,
) {
  it("preserves the cause and message for " <> inspect(reply), fn() {
    // Arrange
    let sql = "select 1 as id"
    // Act
    let response = receive_response(version, sql, reply).result
    // Assert
    response
    |> map_error(fn(error) { #(get_cause(error), get_message(error)) })
    |> should
    |> be_equal(Error(#(cause, message)))
    |> or_fail_with("Expected the typed cause and its diagnostic")
  })
}

fn failure_tests(version: Int) {
  group("SQL explanation failures", [
    failure_case(
      version,
      Version("15.20"),
      ServerTooOld("15.20"),
      "PostgreSQL 15.20 is not supported: dream_model needs PostgreSQL 16 or newer, because older versions do not record which columns an outer join can make NULL",
    ),
    failure_case(
      version,
      Version("20.0"),
      ServerTooNew("20.0"),
      "PostgreSQL 20.0 is not supported yet: dream_model is tested on PostgreSQL 16 to 19, and it reads PostgreSQL's analyzed query, whose form can change in each major version",
    ),
    failure_case(
      version,
      Version("devel"),
      UnreadableVersion("devel"),
      "cannot read the PostgreSQL version from \"devel\"",
    ),
    failure_case(
      version,
      WithoutNotice,
      MissingQueryNotice,
      "PostgreSQL sent no analyzed query; the connection must use the options -c debug_print_rewritten=on -c debug_pretty_print=on -c client_min_messages=log",
    ),
    failure_case(
      version,
      ReplaceNotice(<<"bad":utf8>>),
      MalformedQueryNotice,
      "cannot read PostgreSQL's analyzed query: its lines are not lines that PostgreSQL's pretty_format_node_dump writes",
    ),
    failure_case(
      version,
      ReplaceConversion("("),
      IncompleteQueryNotice,
      "cannot read PostgreSQL's analyzed query: the node text ends too early",
    ),
    failure_case(
      version,
      ReplaceConversion(")"),
      UnexpectedQueryToken(")"),
      "cannot read PostgreSQL's analyzed query: unexpected token ) in the node text",
    ),
    failure_case(
      version,
      ReplaceConversion("(b x)"),
      InvalidQueryInteger("x"),
      "cannot read PostgreSQL's analyzed query: x in a list of numbers is not a number",
    ),
    failure_case(
      version,
      ReplaceConversion("({QUERY} {QUERY})"),
      QueryCountMismatch(2, 0),
      "rewriting gave 2 queries, and 0 of them return the result; dream_model needs exactly one (rules can cause this)",
    ),
  ])
}
