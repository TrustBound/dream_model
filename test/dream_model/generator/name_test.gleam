//// Tests for `dream_model/internal/generator/name`.

import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/project.{Project, generate_model}
import gleam/list.{map}
import gleam/string.{contains, split_once, trim}

pub fn tests(version: Int) -> TestSuite {
  describe("dream_model/internal/generator/name", [
    group(
      "to_value_name",
      map(
        [
          #("email", Ok("email")),
          #("createdAt", Ok("created_at")),
          #("Total Count", Ok("total_count")),
          #("user2Id", Ok("user2_id")),
          #("__a__b__", Ok("a_b")),
          #("type", Ok("type_")),
          #("?column?", Ok("column")),
          #("2fast", Error(Nil)),
          #("???", Error(Nil)),
          #("", Error(Nil)),
        ],
        fn(example) {
          let #(sql_name, expected) = example
          it(
            "gives " <> string_of(expected) <> " for '" <> sql_name <> "'",
            fn() {
              // Act
              let found = read_field(version, sql_name)

              // Assert
              found
              |> should
              |> be_equal(expected)
              |> or_fail_with("Expected " <> string_of(expected))
            },
          )
        },
      ),
    ),
    group("to_type_name", [
      it("gives UserAccount for user_account", fn() {
        // Act
        let assert Ok(text) =
          generate_model(
            Project(version, "user_account", [
              #("get.sql", "select id, email from users"),
            ]),
          )
        let assert Ok(#(_, definition)) = split_once(text, "pub type ")
        let assert Ok(#(found, _)) = split_once(definition, " {")

        // Assert
        found
        |> should
        |> be_equal("UserAccount")
        |> or_fail_with("Expected UserAccount")
      }),
    ]),
    group("avoid_keyword", [
      it("adds _ to a keyword", fn() {
        // Act
        let assert Ok(found) = read_field(version, "use")

        // Assert
        found
        |> should
        |> be_equal("use_")
        |> or_fail_with("Expected use_")
      }),
      it("keeps a name that is not a keyword", fn() {
        // Act
        let assert Ok(found) = read_field(version, "user")

        // Assert
        found
        |> should
        |> be_equal("user")
        |> or_fail_with("Expected user")
      }),
    ]),
  ])
}

fn string_of(found: Result(String, Nil)) -> String {
  case found {
    Ok(value) -> value
    Error(Nil) -> "no name"
  }
}

/// Ask for two columns so the command writes named record fields.
fn read_field(version: Int, name: String) -> Result(String, Nil) {
  let sql = "select id as \"" <> name <> "\", email as other from users"
  let project = Project(version, "user_account", [#("get.sql", sql)])
  case generate_model(project) {
    Error(problems) -> {
      let assert [problem, ..] = problems
      let assert True = is_invalid_identifier(problem.message)
      Error(Nil)
    }
    Ok(text) -> {
      let assert Ok(#(_, fields)) = split_once(text, "UserAccount(")
      let assert Ok(#(first, _)) = split_once(fields, ":")
      Ok(trim(first))
    }
  }
}

fn is_invalid_identifier(message: String) -> Bool {
  contains(message, "has no Gleam name")
  || contains(message, "zero-length delimited identifier")
}
