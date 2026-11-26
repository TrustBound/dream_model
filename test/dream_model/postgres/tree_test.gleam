//// Tests for `dream_model/postgres/tree`.

import dream_model/postgres/node.{
  NotAnInteger, UnexpectedEnd, UnexpectedToken, node_name,
}
import dream_model/postgres/node_dump.{format}
import dream_model/postgres/tree.{
  type TreeError, AmbiguousLineBreak, NoTreeNotice, QueryFailed, UnknownVersion,
  UnreadableLines, UnreadableTree, VersionNotTested, VersionTooOld,
  WrongQueryCount, capture, check_version, error_to_string, tree_options,
}
import dream_model/postgres/wire.{
  type Connection, Config, ServerError, TlsRefused, close, parse_url,
  simple_query,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/fake_server.{
  ReceiveMessage, ReceiveStartup, Send, authentication_ok, message, ready, start,
}
import fixtures/servers.{default_database}
import gleam/bit_array.{from_string}
import gleam/list.{filter}
import gleam/result.{map, map_error, replace, try}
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

fn tree_connection(version: Int) -> Connection {
  let assert Ok(config) = parse_url(servers.url(version, default_database))
  let assert Ok(connection) =
    wire.connect(Config(..config, options: tree_options))
  connection
}

fn capture_case(
  name: String,
  version: Int,
  setup: String,
  sql: String,
  expected: Result(String, TreeError),
) {
  it(name, fn() {
    // Arrange
    let connection = tree_connection(version)
    let _ = simple_query(connection, setup)

    // Act
    let captured = capture(connection, sql)
    let _ = close(connection)

    // Assert
    captured
    |> map(fn(captured) { node_name(captured.query) })
    |> map_error(without_server_fields)
    |> should
    |> be_equal(expected)
    |> or_fail_with("Expected the capture result")
  })
}

/// Keeps only the SQLSTATE of a server error, so the test does not depend
/// on the file and line that PostgreSQL reports.
fn without_server_fields(error: TreeError) -> TreeError {
  case error {
    QueryFailed(ServerError(fields)) ->
      QueryFailed(ServerError(filter(fields, fn(field) { field.0 == "C" })))
    other -> other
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
    capture_case(
      "skips the other notices",
      version,
      "set debug_print_parse = on",
      "select 1 as a",
      Ok("QUERY"),
    ),
    capture_case(
      "returns QueryFailed when PostgreSQL rejects the statement",
      version,
      "select 1",
      "select nope",
      Error(QueryFailed(ServerError([#("C", "42703")]))),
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
      "create temporary table quiet (a int); create rule quiet_nothing as on insert to quiet do instead nothing",
      "insert into quiet values (1)",
      Error(WrongQueryCount(0, 0)),
    ),
    it("returns NoTreeNotice on a connection without the tree options", fn() {
      // Arrange
      let connection = servers.connect(version, default_database)

      // Act
      let captured = capture(connection, "select 1")
      let _ = close(connection)

      // Assert
      captured
      |> replace(Nil)
      |> should
      |> be_equal(Error(NoTreeNotice))
      |> or_fail_with("Expected NoTreeNotice")
    }),
    capture_case(
      "chooses a reading by the columns of a join",
      version,
      "select 1",
      "select 1 as one from (select 1 as "
        <> "\""
        <> repeat("(", 37)
        <> "a\""
        <> ", 2 as b) s cross join (select 3 as c) t",
      Ok("QUERY"),
    ),
    capture_case(
      "chooses a reading by the columns of the functions of a range",
      version,
      "select 1",
      "select 1 as one from rows from (generate_series(1, 2), generate_series(1, 2)) as f("
        <> "\""
        <> repeat("(", 37)
        <> "a\""
        <> ", b)",
      Ok("QUERY"),
    ),
    capture_case(
      "chooses a reading by the columns of a VALUES list",
      version,
      "select 1",
      "select 1 as one from (values (1, 2)) as v("
        <> "\""
        <> repeat("(", 37)
        <> "a\""
        <> ", b)",
      Ok("QUERY"),
    ),
    capture_case(
      "chooses a reading by the columns of a CTE",
      version,
      "select 1",
      "with c("
        <> "\""
        <> repeat("(", 37)
        <> "a\""
        <> ", b) as (select 1, 2) select 1 as one from c",
      Ok("QUERY"),
    ),
    capture_case(
      "chooses a reading by the catalog, with a table alias, a dropped column and a table with no column",
      version,
      "create temporary table zero_columns (); create temporary table two_columns (a int, x int, b int, c int); alter table two_columns drop column x",
      "select 1 as one from zero_columns, two_columns as t("
        <> "\""
        <> repeat("(", 37)
        <> "a\""
        <> ", b)",
      Ok("QUERY"),
    ),
    fake_case(
      "returns UnreadableLines for a notice whose lines PostgreSQL cannot write",
      <<"({QUERY":utf8>>,
      Error(UnreadableLines),
    ),
    fake_case(
      "returns UnreadableLines when no reading of a line break is node text",
      <<repeat("(", 78):utf8, "\nb\n":utf8>>,
      Error(UnreadableLines),
    ),
    fake_case(
      "returns UnreadableLines when no reading has the columns of its entry",
      format(from_string(
        "({QUERY :commandType 1 :canSetTag true :rtable ({RANGETBLENTRY :eref {ALIAS :aliasname s :colnames (\""
        <> repeat("\\(", 37)
        <> "a\" \"b\")} :rtekind 1 :subquery {QUERY :targetList ({TARGETENTRY :resjunk false} {TARGETENTRY :resjunk false} {TARGETENTRY :resjunk false})}})})",
      )),
      Error(UnreadableLines),
    ),
    fake_case(
      "returns AmbiguousLineBreak when two readings of a list agree",
      format(from_string(
        "({QUERY :commandType 1 :canSetTag true :targetList <> :x (\""
        <> repeat("\\(", 37)
        <> "a\" \"b\")})",
      )),
      Error(AmbiguousLineBreak("\"" <> repeat("\\(", 37) <> "a\"\"b\"")),
    ),
    it("returns UnreadableLines for a notice that is not node text", fn() {
      // Arrange
      let notice =
        message("N", <<
          "M":utf8, "rewritten parse tree:":utf8, 0, "D":utf8, "({QUERY\n":utf8,
          0, 0,
        >>)
      let url =
        start([
          ReceiveStartup,
          Send(authentication_ok()),
          Send(ready()),
          ReceiveMessage,
          ReceiveMessage,
          ReceiveMessage,
          Send(notice),
          Send(ready()),
        ])
      let assert Ok(connection) = parse_url(url) |> try(wire.connect)

      // Act
      let captured = capture(connection, "select 1")
      let _ = close(connection)

      // Assert
      captured
      |> replace(Nil)
      |> should
      |> be_equal(Error(UnreadableLines))
      |> or_fail_with("Expected UnreadableLines")
    }),
  ])
}

/// Captures on a fake server that sends a tree notice with `detail` and no
/// result columns.
fn fake_case(name: String, detail: BitArray, expected: Result(Nil, TreeError)) {
  it(name, fn() {
    // Arrange
    let notice =
      message("N", <<
        "M":utf8, "rewritten parse tree:":utf8, 0, "D":utf8, detail:bits, 0, 0,
      >>)
    let url =
      start([
        ReceiveStartup,
        Send(authentication_ok()),
        Send(ready()),
        ReceiveMessage,
        ReceiveMessage,
        ReceiveMessage,
        Send(notice),
        Send(ready()),
      ])
    let assert Ok(connection) = parse_url(url) |> try(wire.connect)

    // Act
    let captured = capture(connection, "select 1")
    let _ = close(connection)

    // Assert
    captured
    |> replace(Nil)
    |> should
    |> be_equal(expected)
    |> or_fail_with("Expected the capture result")
  })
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
      QueryFailed(TlsRefused),
      "the URL asks for TLS (sslmode), and the PostgreSQL server does not offer it",
    ),
    text_case(
      NoTreeNotice,
      "PostgreSQL sent no analyzed query; the connection must use the options -c debug_print_rewritten=on -c debug_pretty_print=off -c client_min_messages=log",
    ),
    text_case(
      UnreadableLines,
      "cannot read PostgreSQL's analyzed query: its lines are not lines that PostgreSQL's format_node_dump writes",
    ),
    text_case(
      AmbiguousLineBreak("\\(\\("),
      "cannot read PostgreSQL's analyzed query: PostgreSQL broke a line inside or next to the name \\(\\(, and the text has two readings that both agree with the catalog and with the column names that PostgreSQL gives; change the name",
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
