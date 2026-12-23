//// PostgreSQL result names and notice formatting for difficult names.

import dream_model/explanation.{load_explanation}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/tree_schema.{with_tree_schema}
import fixtures/tree_server.{observation}
import fixtures/wide_names.{wide_names}
import gleam/result.{map}
import gleam/string.{join, repeat}
import matchers/be_read_back_exactly.{be_read_back_exactly}
import matchers/extract_result_names.{extract_result_names}

const joint_names =
  "select 1 as \"a)\", 2 as \"a):colnames\", 3 as \"x}:location\", 4 as \":inh\", 5 as \"p):x\""

const checked_view_setup =
  "create table checked_base (a int, b text); create table checked_log (a int); create view checked_view as select a, b from checked_base where a > 0 with check option; create rule checked_also as on insert to checked_view do also insert into checked_log values (new.a)"

pub fn tests(version: Int) -> TestSuite {
  describe("hostile names on PostgreSQL", [
    it("gives each name that ends in ) or } exactly", fn() {
      // Act
      let captured =
        with_tree_schema(version, "", fn(session, _, _) {
          load_explanation(joint_names, session) |> map(fn(pair) { pair.0 })
        })

      // Assert
      captured
      |> should
      |> extract_result_names
      |> be_equal(Ok(["a)", "a):colnames", "x}:location", ":inh", "p):x"]))
      |> or_fail_with("Expected each name")
    }),
    it("reads back the lines of names that end in ) or } exactly", fn() {
      // Act
      let described =
        with_tree_schema(version, "", fn(session, _, server) {
          let assert Ok(_) = load_explanation(joint_names, session)
          observation(server)
        })

      // Assert
      described
      |> should
      |> be_read_back_exactly
      |> or_fail_with("Expected the exact lines")
    }),
    it("gives names of 31 braces, parentheses and newlines exactly", fn() {
      // Arrange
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
      let captured =
        with_tree_schema(version, "", fn(session, _, _) {
          load_explanation(sql, session) |> map(fn(pair) { pair.0 })
        })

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
    it("gives the name of a column under 30 nested subqueries", fn() {
      // Arrange
      let sql =
        "select * from "
        <> repeat("(select * from ", 30)
        <> "(select 1 as \"d)\") as \"e}\""
        <> repeat(") as \"e}\"", 30)

      // Act
      let captured =
        with_tree_schema(version, "", fn(session, _, _) {
          load_explanation(sql, session) |> map(fn(pair) { pair.0 })
        })

      // Assert
      captured
      |> should
      |> extract_result_names
      |> be_equal(Ok(["d)"]))
      |> or_fail_with("Expected the name d)")
    }),
    it("gives 17 column names of 38 parentheses", fn() {
      // Arrange
      let setup =
        "create table wide (\"" <> join(wide_names, "\" int, \"") <> "\" int)"

      // Act
      let captured =
        with_tree_schema(version, setup, fn(session, _, _) {
          load_explanation("select * from wide", session)
          |> map(fn(pair) { pair.0 })
        })

      // Assert
      captured
      |> should
      |> extract_result_names
      |> be_equal(Ok(wide_names))
      |> or_fail_with("Expected the 17 names")
    }),
    it(
      "reads back the lines of a write through a view with a check option and a rule exactly",
      fn() {
        // Act
        let described =
          with_tree_schema(version, checked_view_setup, fn(session, _, server) {
            let assert Ok(_) =
              load_explanation(
                "insert into checked_view values ($1, $2)",
                session,
              )
            observation(server)
          })

        // Assert
        described
        |> should
        |> be_read_back_exactly
        |> or_fail_with("Expected the exact lines")
      },
    ),
  ])
}
