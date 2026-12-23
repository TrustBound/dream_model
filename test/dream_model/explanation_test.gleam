//// Exercise SQL explanations, typed refusals, and the independent
//// row oracle that checks promises against actual PostgreSQL data.

import dream_errors.{get_cause, get_message}
import dream_model/explanation.{
  ColumnMismatch, MalformedQueryNotice, ServerTooOld, start_session,
}
import dream_postgres/codec
import dream_postgres/query.{one, query}
import dream_postgres/row.{single}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/model_database
import fixtures/pretty_format.{pretty_format}
import fixtures/promises.{BrokenPromise, broken_promise_to_string, validate_row}
import fixtures/servers.{connect, default_database}
import fixtures/statement.{read_statement, receive_response}
import fixtures/tree_server.{ReplaceNotice}
import gleam/list.{map}
import gleam/option.{None, Some}
import gleam/result.{map_error}
import snippets/explanations/close.{disconnect_from_project}
import snippets/explanations/column.{explain_nickname}
import snippets/explanations/open.{connect_to_project}
import snippets/explanations/parameter.{explain_input}
import snippets/explanations/query.{explain_posts} as _

pub fn tests(version: Int) -> TestSuite {
  describe("SQL explanation session", [
    it("reports the server major version", fn() {
      // Arrange
      let url = servers.url(version, default_database)
      // Act
      let major =
        read_statement("select 1 as id", url)
        |> result.map(fn(info) { info.postgres_version })
      // Assert
      major
      |> should
      |> be_equal(Ok(version))
      |> or_fail_with("Expected the version of this database")
    }),
    it("refuses PostgreSQL 15 and retains the exact version", fn() {
      // Arrange
      let admin = connect(15, default_database)
      let assert Ok(version) =
        query("SELECT current_setting('server_version')")
        |> one(single(codec.text), admin)
      servers.close(admin)
      // Act
      let failed =
        start_session(servers.url(15, default_database)) |> map_error(get_cause)
      // Assert
      failed
      |> should
      |> be_equal(Error(ServerTooOld(version)))
      |> or_fail_with("Expected PostgreSQL 15 to be refused")
    }),
    failed_connection(
      "rejects a non-PostgreSQL URL",
      "http://example.com",
      "the config is not valid: the database URL is not valid: the scheme http is not postgres or postgresql",
    ),
    failed_connection(
      "keeps a refused connection reason",
      "postgresql://u:p@127.0.0.1:1/d?sslmode=disable",
      "dream_model.server_version: 127.0.0.1:1 refused the connection",
    ),
    it("reports invalid notice formatting", fn() {
      // Act
      let received =
        receive_response(version, "select 1", ReplaceNotice(<<"bad":utf8>>))
      let actual =
        received.result
        |> map_error(fn(reason) { #(get_cause(reason), get_message(reason)) })
      // Assert
      actual
      |> should
      |> be_equal(
        Error(#(
          MalformedQueryNotice,
          "cannot read PostgreSQL's analyzed query: its lines are not lines that PostgreSQL's pretty_format_node_dump writes",
        )),
      )
      |> or_fail_with("Expected the rejected notice")
    }),
    it(
      "reports when Describe and the query disagree about the column count",
      fn() {
        // Arrange
        let notice = <<
          "({QUERY :canSetTag true :commandType 1 :targetList ({TARGETENTRY :expr {CONST :constisnull false} :resno 1 :resjunk false})})":utf8,
        >>
        // Act
        let received =
          receive_response(
            version,
            "select 1,2",
            ReplaceNotice(pretty_format(notice)),
          )
        let actual =
          received.result
          |> map_error(fn(reason) { #(get_cause(reason), get_message(reason)) })
        // Assert
        actual
        |> should
        |> be_equal(
          Error(#(
            ColumnMismatch(1, 2),
            "the analyzed query has 1 result columns, and Describe reported 2",
          )),
        )
        |> or_fail_with("Expected both field counts")
      },
    ),
    it("explains every rejected hint", fn() {
      // Arrange
      let sql =
        "-- not null: email, n, nope\nselect email,count(*) as n from users group by email"
      // Act
      let result =
        read_statement(sql, model_database.url(version))
        |> map_error(get_message)
      // Assert
      result
      |> should
      |> be_equal(Error(
        "hint 'not null: email' names a table column; the schema decides it (NOT NULL in schema); hint 'not null: n' is not needed: the column is never NULL by rule (count(...) never returns NULL); remove the hint; hint names 'nope', which is not a result column",
      ))
      |> or_fail_with("Expected all three hints")
    }),
    check_row_tests(),
  ])
}

pub fn example_tests(version: Int) -> TestSuite {
  describe("editor guide", [
    it("a missing post is optional and email is required", fn() {
      // Arrange
      let url = model_database.url(version)
      // Act
      let fields =
        explain_posts(url)
        |> result.map(fn(columns) {
          map(columns, fn(c) { #(c.name, c.not_null) })
        })
      // Assert
      fields
      |> should
      |> be_equal(Ok([#("email", True), #("title", False)]))
      |> or_fail_with("Expected the field decisions in order")
    }),
    it("opens a session and releases both connections", fn() {
      // Arrange
      let url = model_database.url(version)
      // Act
      let result =
        connect_to_project(url) |> result.map(disconnect_from_project)
      // Assert
      result
      |> should
      |> be_equal(Ok(Nil))
      |> or_fail_with("Expected a complete session")
    }),
    it("describes the nullable field reason", fn() {
      // Act
      let text = explain_nickname()
      // Assert
      text
      |> should
      |> be_equal("column allows NULL")
      |> or_fail_with("Expected a column message")
    }),
    it("describes a required parameter", fn() {
      // Act
      let text = explain_input()
      // Assert
      text
      |> should
      |> be_equal("required")
      |> or_fail_with("Expected a parameter message")
    }),
  ])
}

fn failed_connection(title, url, message) {
  it(title, fn() {
    // Act
    let error = start_session(url) |> map_error(get_message)
    // Assert
    error
    |> should
    |> be_equal(Error(message))
    |> or_fail_with("Expected connection failure details")
  })
}

fn check_row_tests() {
  group("check_row", [
    it("returns BrokenPromise for NULL in a hinted column", fn() {
      // Arrange
      let columns = [
        #("a", False),
        #("n", True),
      ]

      // Act
      let checked = validate_row(columns, "newest", [None, None])

      // Assert
      checked
      |> should
      |> be_equal(Error(BrokenPromise("newest", "n")))
      |> or_fail_with("Expected the broken promise")
    }),
    it("accepts NULL in a column without a hint", fn() {
      // Arrange
      let columns = [
        #("a", False),
        #("n", True),
      ]

      // Act
      let checked = validate_row(columns, "newest", [None, Some("1")])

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
