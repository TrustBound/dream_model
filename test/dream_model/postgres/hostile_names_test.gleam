//// Names that PostgreSQL's formatter breaks in hard places, on each
//// server: `capture` gives each name exactly, and `read` gives the node
//// text that breaks into the exact lines of the notice.

import dream_model/postgres/tree.{capture}
import dream_model/postgres/wire.{close}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/servers.{tree_connection}
import gleam/string.{repeat}
import matchers/extract_result_names.{extract_result_names}

pub fn tests(version: Int) -> TestSuite {
  describe("hostile names on PostgreSQL", [
    it("gives names of 31 braces, parentheses and newlines exactly", fn() {
      // Arrange
      let connection = tree_connection(version)
      let sql =
        "select 1 as \""
        <> repeat("}", 31)
        <> "\", 2 as \""
        <> repeat("{", 31)
        <> "\", 3 as \""
        <> repeat("):", 31)
        <> "\", 4 as \""
        <> repeat(")\n", 31)
        <> "\""

      // Act
      let captured = capture(connection, sql)
      let _ = close(connection)

      // Assert
      captured
      |> should
      |> extract_result_names
      |> be_equal(
        Ok([
          repeat("}", 31),
          repeat("{", 31),
          repeat("):", 31),
          repeat(")\n", 31),
        ]),
      )
      |> or_fail_with("Expected each name")
    }),
  ])
}
