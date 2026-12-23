//// PostgreSQL nodes arrive as the text of the server's encoding
//// conversion result. Check what a caller can accept or must reject.

import dream_errors.{get_message}
import dream_model/decision.{
  type ColumnReason, ColumnUntraceable, NonNullConstant, RangeResult,
}
import dream_test/matchers.{be_equal, be_error, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/statement.{receive_response}
import fixtures/tree_server.{ReplaceConversion}
import gleam/result.{map, map_error}

pub fn tests(version: Int) -> TestSuite {
  describe("Analyzed SQL from PostgreSQL", [
    group("read the field before the result", [
      field_case(
        version,
        "reads a node with its fields",
        "{VAR :varno 1 :varattno 2}",
      ),
      field_case(version, "reads <> as Empty", "<>"),
      field_case(version, "reads a list of nodes", "({A :x <>} {B :y 1})"),
      field_case(version, "reads a Bitmapset", "(b 1 2)"),
      field_case(version, "reads an empty Bitmapset", "(b)"),
      field_case(version, "reads a list of integers", "(i 3)"),
      field_case(version, "reads a list of oids", "(o 23 25)"),
      field_case(version, "reads a list of transaction ids", "(x 7)"),
      field_case(
        version,
        "reads a field of more than one token as a list",
        "{CONST :constvalue 4 [ 1 0 0 0 ] :location 7}",
      ),
      field_case(
        version,
        "reads a field without a value before the end of the node as Empty",
        "{A :b}",
      ),
      field_case(version, "reads line breaks as spaces", "{A\n:b\n1}"),
      field_case(version, "reads a string without its quotes", "(\"a\" \"\")"),
      field_case(
        version,
        "takes the first token after a field name as its value, even :resno",
        "{TARGETENTRY :resname :resno :resno 1}",
      ),
      field_case(
        version,
        "reads an escaped <> as the text <>",
        "{A :resname \\<>}",
      ),
      field_case(
        version,
        "reads escaped braces and parentheses",
        "{A :resname \\{\\)\\(\\}}",
      ),
      field_case(version, "reads an escaped backslash", "{A :resname a\\\\b}"),
      field_case(version, "reads an escaped newline", "{A :resname x\\\ny}"),
      field_case(
        version,
        "reads an escaped space in a string",
        "(\"Weird\\ Name\")",
      ),
      field_case(version, "reads a quote inside a string", "(\"with\"quote\")"),

      field_case(
        version,
        "escaped tokens and a quoted value separated by a newline",
        "({A :b \\ c\n\"d\"})",
      ),
    ]),
    parse_error_tests(version),
    accessor_tests(version),
  ])
}

fn field_case(version: Int, name: String, field: String) {
  it(name, fn() {
    // Arrange
    let body =
      "({QUERY :canSetTag true :commandType 1 :extra "
      <> field
      <> " :targetList ({TARGETENTRY :expr {CONST :constisnull false} :resno 1 :resjunk false})})"
    // Act
    let result =
      receive_response(version, "select 1 as id", ReplaceConversion(body)).result
    // Assert
    result
    |> map(fn(info) {
      let assert [column] = info.columns
      #(column.name, column.not_null, column.reason)
    })
    |> should
    |> be_equal(Ok(#("id", True, NonNullConstant)))
    |> or_fail_with("Expected the field to leave the result intact")
  })
}

fn error_case(version: Int, name: String, text: String, expected: String) {
  it(name, fn() {
    // Arrange
    let reply = ReplaceConversion(text)
    // Act
    let result = receive_response(version, "select 1 as id", reply).result
    // Assert
    result
    |> map_error(get_message)
    |> should
    |> be_error()
    |> be_equal("cannot read PostgreSQL's analyzed query: " <> expected)
    |> or_fail_with("Expected the exact offending token")
  })
}

fn describe_token(token: String) {
  "unexpected token " <> token <> " in the node text"
}

fn describe_number(token: String) {
  token <> " in a list of numbers is not a number"
}

fn parse_error_tests(version: Int) {
  group("parse errors", [
    error_case(
      version,
      "refuses a lone quote: the node writer escapes a quote at the start",
      "\"",
      describe_token("\""),
    ),
    error_case(
      version,
      "refuses a string whose last quote is escaped",
      "(\"a\\\")",
      describe_token("\"a\\\""),
    ),
    error_case(
      version,
      "refuses empty text",
      "",
      "the node text ends too early",
    ),
    error_case(
      version,
      "refuses a node without its end",
      "{A :b 1",
      "the node text ends too early",
    ),
    error_case(
      version,
      "refuses a node without its name",
      "{",
      describe_token("{"),
    ),
    error_case(
      version,
      "refuses a list without its end",
      "(1 2",
      "the node text ends too early",
    ),
    error_case(
      version,
      "refuses a closing parenthesis",
      ")",
      describe_token(")"),
    ),
    error_case(version, "refuses a closing brace", "}", describe_token("}")),
    error_case(
      version,
      "refuses a list where a field name must be",
      "{A (",
      describe_token("("),
    ),
    error_case(
      version,
      "refuses a token where a field name must be",
      "{A 1}",
      describe_token("1"),
    ),
    error_case(
      version,
      "refuses text after the value",
      "1 2",
      describe_token("2"),
    ),
    error_case(
      version,
      "refuses a word in a list of numbers",
      "(b 1 x)",
      describe_number("x"),
    ),
    error_case(
      version,
      "refuses a node in a list of numbers",
      "(b 1 {",
      describe_number("{"),
    ),
    error_case(
      version,
      "refuses a list of numbers without its end",
      "(b 1",
      "the node text ends too early",
    ),
  ])
}

fn accessor_tests(version: Int) {
  group("read output fields and nested values", [
    it("retains a trailing backslash as a single value", fn() {
      // Arrange
      let reply = ReplaceConversion("a\\")
      // Act
      let result = receive_response(version, "select 1 as id", reply).result
      // Assert
      result
      |> map_error(get_message)
      |> should
      |> be_error()
      |> be_equal(
        "rewriting gave 1 queries, and 0 of them return the result; dream_model needs exactly one (rules can cause this)",
      )
      |> or_fail_with("Expected a value without a result")
    }),
    source_case(
      version,
      RangeResult("unknown"),
      "missing column reference",
      "{VAR :varno 1 :varattno 1}",
      "<>",
    ),
    source_case(
      version,
      ColumnUntraceable,
      "invalid index",
      "{VAR :varno x :varattno 1}",
      "({RANGETBLENTRY :rtekind 1 :relid 0})",
    ),
    source_case(
      version,
      RangeResult("unknown"),
      "non-list table",
      "{VAR :varno 2 :varattno 1}",
      "x",
    ),
    source_case(
      version,
      RangeResult("unknown"),
      "integer list as table",
      "{VAR :varno 3 :varattno 1}",
      "(b 1 2)",
    ),
    source_case(
      version,
      ColumnUntraceable,
      "single entry with missing subquery",
      "{VAR :varno 1 :varattno 2}",
      "{RANGETBLENTRY :rtekind 1}",
    ),
  ])
}

fn source_case(
  version: Int,
  expected: ColumnReason,
  name: String,
  expr: String,
  table: String,
) {
  it(name, fn() {
    // Arrange
    let body =
      "({QUERY :canSetTag true :commandType 1 :rtable "
      <> table
      <> " :targetList ({TARGETENTRY :expr "
      <> expr
      <> " :resno 1 :resjunk false})})"
    // Act
    let result =
      receive_response(version, "select 1 as id", ReplaceConversion(body)).result
    // Assert
    result
    |> map(fn(info) {
      let assert [column] = info.columns
      #(column.not_null, column.reason)
    })
    |> should
    |> be_equal(Ok(#(False, expected)))
    |> or_fail_with("Expected a conservative decision")
  })
}
