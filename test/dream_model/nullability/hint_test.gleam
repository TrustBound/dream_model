//// Exercise NULL hints through the command with a real schema. Each
//// report shows the resulting types as well as the reason for each one.

import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/generator.{Outcome}
import fixtures/model_database.{url}
import fixtures/project.{Project, run_explanation}

pub fn tests(version: Int) -> TestSuite {
  describe("model NULL hints", [
    group("leading comments", [
      it("uses the schema without hints", fn() {
        // Arrange
        let sql = "-- just a comment\nselect id from users"
        let input = Project(version, "app/models/sample", [#("find.sql", sql)])
        let expected =
          Outcome(
            0,
            "src/app/models/sample/find.sql\n\n  id         Int\n             public.users.id is declared NOT NULL.\n\nNo files written.\n",
          )
        // Act
        let report = run_explanation(input, url(version))
        // Assert
        report
        |> should
        |> be_equal(expected)
        |> or_fail_with("Expected the NULL decisions for " <> sql)
      }),
      it("reads every hint in any case without duplicates", fn() {
        // Arrange
        let sql =
          "  --NOT NULL: a, b\n-- not null : b,,c\n-- Nullable: d\n-- params: x, y?\n-- other: z\nselect lower(email) as a, upper(email) as b, lower(nickname) as c, id as d from users where id = $1 or nickname = $2"
        let input = Project(version, "app/models/sample", [#("find.sql", sql)])
        let expected =
          Outcome(
            0,
            "src/app/models/sample/find.sql\n\n  a          String\n             not null hint, checked on every row.\n  b          String\n             not null hint, checked on every row.\n  c          String\n             not null hint, checked on every row.\n  d          Option(Int)\n             nullable hint.\n  $1 x       Int\n             required.\n  $2 y       Option(String)\n             params hint.\n\nNo files written.\n",
          )
        // Act
        let report = run_explanation(input, url(version))
        // Assert
        report
        |> should
        |> be_equal(expected)
        |> or_fail_with("Expected the NULL decisions for " <> sql)
      }),
      it("ignores hints after the first SQL token", fn() {
        // Arrange
        let sql =
          "-- not null: a\n\n-- nullable: b\nselect lower(email) as a, id as b\n-- params: id?\n-- nullable: email\nfrom users"
        let input = Project(version, "app/models/sample", [#("find.sql", sql)])
        let expected =
          Outcome(
            0,
            "src/app/models/sample/find.sql\n\n  a          String\n             not null hint, checked on every row.\n  b          Option(Int)\n             nullable hint.\n\nNo files written.\n",
          )
        // Act
        let report = run_explanation(input, url(version))
        // Assert
        report
        |> should
        |> be_equal(expected)
        |> or_fail_with("Expected the NULL decisions for " <> sql)
      }),
      it("takes the last params line", fn() {
        // Arrange
        let sql =
          "-- params: a?\n-- params: b\nselect id from users where id = $1"
        let input = Project(version, "app/models/sample", [#("find.sql", sql)])
        let expected =
          Outcome(
            0,
            "src/app/models/sample/find.sql\n\n  id         Int\n             public.users.id is declared NOT NULL.\n  $1 b       Int\n             required.\n\nNo files written.\n",
          )
        // Act
        let report = run_explanation(input, url(version))
        // Assert
        report
        |> should
        |> be_equal(expected)
        |> or_fail_with("Expected the NULL decisions for " <> sql)
      }),
    ]),
    group("parameter names", [
      it("makes the marked parameter optional", fn() {
        // Arrange
        let sql =
          "-- params: a, b?\nselect id from users where id = $1 and nickname = $2"
        let input = Project(version, "app/models/sample", [#("find.sql", sql)])
        let expected =
          Outcome(
            0,
            "src/app/models/sample/find.sql\n\n  id         Int\n             public.users.id is declared NOT NULL.\n  $1 a       Int\n             required.\n  $2 b       Option(String)\n             params hint.\n\nNo files written.\n",
          )
        // Act
        let report = run_explanation(input, url(version))
        // Assert
        report
        |> should
        |> be_equal(expected)
        |> or_fail_with("Expected the NULL decisions for " <> sql)
      }),
      it("keeps an unmarked parameter required", fn() {
        // Arrange
        let sql =
          "-- params: a?, b\nselect id from users where id = $1 and nickname = $2"
        let input = Project(version, "app/models/sample", [#("find.sql", sql)])
        let expected =
          Outcome(
            0,
            "src/app/models/sample/find.sql\n\n  id         Int\n             public.users.id is declared NOT NULL.\n  $1 a       Option(Int)\n             params hint.\n  $2 b       String\n             required.\n\nNo files written.\n",
          )
        // Act
        let report = run_explanation(input, url(version))
        // Assert
        report
        |> should
        |> be_equal(expected)
        |> or_fail_with("Expected the NULL decisions for " <> sql)
      }),
      it("refuses a parameter after the final name", fn() {
        // Arrange
        let sql =
          "-- params: a?\nselect id from users where id = $1 and nickname = $2"
        let input = Project(version, "app/models/sample", [#("find.sql", sql)])
        let expected =
          Outcome(
            1,
            "src/app/models/sample/find.sql:1: the 'params' hint names 1 parameters, and the statement has 2; name every parameter, in order\ndream_model wrote nothing: 1 problem(s).\n",
          )
        // Act
        let report = run_explanation(input, url(version))
        // Assert
        report
        |> should
        |> be_equal(expected)
        |> or_fail_with("Expected the NULL decisions for " <> sql)
      }),
      it("infers a required parameter without a params line", fn() {
        // Arrange
        let sql = "select id from users where id = $1"
        let input = Project(version, "app/models/sample", [#("find.sql", sql)])
        let expected =
          Outcome(
            0,
            "src/app/models/sample/find.sql\n\n  id         Int\n             public.users.id is declared NOT NULL.\n  $1 id      Int\n             required.\n\nNo files written.\n",
          )
        // Act
        let report = run_explanation(input, url(version))
        // Assert
        report
        |> should
        |> be_equal(expected)
        |> or_fail_with("Expected the NULL decisions for " <> sql)
      }),
    ]),
  ])
}
