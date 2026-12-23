//// SQL hints as a developer sees them in the generated app, including
//// source locations when a directive conflicts with the statement.

import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/project.{
  type Problem, Problem, Project, generate_file, generate_model,
}
import gleam/list.{all}
import gleam/result.{map}
import gleam/string.{contains}

pub fn tests(version: Int) -> TestSuite {
  describe("model query hints", [
    parse_tests(version),
    refusal_tests(version),
    name_tests(version),
  ])
}

fn refused(version: Int, sql: String) -> Result(String, List(Problem)) {
  generate_model(Project(version, "app/models/sample", [#("find.sql", sql)]))
}

fn parse_tests(version: Int) {
  group("parse", [
    it("uses the default list result for a plain comment", fn() {
      // Arrange
      let input =
        Project(version, "app/models/sample", [
          #("find.sql", "-- a comment\nselect id from users"),
        ])
      let expected = ["Result(List(Sample), Error(PostgresError))"]
      // Act
      let outcome =
        generate_file([input], "app/models/sample.gleam")
        |> map(fn(text) { all(expected, contains(text, _)) })
      // Assert
      outcome
      |> should
      |> be_equal(Ok(True))
      |> or_fail_with(
        "Expected " <> "uses the default list result for a plain comment",
      )
    }),
    it("reads the lines of each repeated unique and element hint", fn() {
      // Arrange
      let sql =
        "-- Returns: One User\n  -- UNIQUE: users_email_key, , users_name_key \n-- unique: users_pkey\n-- not null: a, b\n-- nullable: c\n-- params: id\n-- other: x\n-- Not Null Elements: tags, scores\n-- not null elements: labels\n-- nullable elements: ids, names\nselect lower(email) as a, upper(email) as b, id as c, array[id] as tags, array[id] as scores, array[email::text] as labels, array[id] as ids, array[email::text] as names from users where id = $1"
      // Act
      let outcome = refused(version, sql)
      // Assert
      outcome
      |> should
      |> be_equal(
        Error([
          Problem(
            "src/app/models/sample/find.sql",
            10,
            "hint 'nullable elements: ids' names an unknown parameter; the parameters are id",
          ),
          Problem(
            "src/app/models/sample/find.sql",
            10,
            "hint 'nullable elements: names' names an unknown parameter; the parameters are id",
          ),
          Problem(
            "src/app/models/sample/find.sql",
            2,
            "the statement writes no table, so no unique constraint can fail; remove the hint",
          ),
          Problem(
            "src/app/models/sample/find.sql",
            2,
            "the statement writes no table, so no unique constraint can fail; remove the hint",
          ),
          Problem(
            "src/app/models/sample/find.sql",
            3,
            "the statement writes no table, so no unique constraint can fail; remove the hint",
          ),
        ]),
      )
      |> or_fail_with("Expected the hint diagnostic")
    }),
    it("uses only the comment block at the top of the file", fn() {
      // Arrange
      let input =
        Project(version, "app/models/sample", [
          #(
            "find.sql",
            "-- returns: many\n\nselect email\n-- returns: one User\n-- unique: users_email_key\n-- not null elements: tags\nfrom users",
          ),
        ])
      let expected = ["Result(List(String), Error(PostgresError))"]
      // Act
      let outcome =
        generate_file([input], "app/models/sample.gleam")
        |> map(fn(text) { all(expected, contains(text, _)) })
      // Assert
      outcome
      |> should
      |> be_equal(Ok(True))
      |> or_fail_with(
        "Expected " <> "uses only the comment block at the top of the file",
      )
    }),
    it("reads maybe with another model type", fn() {
      // Arrange
      let input =
        Project(version, "app/models/sample", [
          #(
            "find.sql",
            "-- returns: maybe app/models/user.User\nselect id, email from users",
          ),
        ])
      let expected = [
        "import app/models/user.{type User, User}",
        "Result(Option(User), Error(PostgresError))",
      ]
      // Act
      let outcome =
        generate_file(
          [
            input,
            Project(version, "app/models/user", [
              #("list.sql", "select id, email from users"),
            ]),
          ],
          "app/models/sample.gleam",
        )
        |> map(fn(text) { all(expected, contains(text, _)) })
      // Assert
      outcome
      |> should
      |> be_equal(Ok(True))
      |> or_fail_with("Expected " <> "reads maybe with another model type")
    }),
    it("reads many without a type", fn() {
      // Arrange
      let input =
        Project(version, "app/models/sample", [
          #("find.sql", "--returns:many\nselect id, email from users"),
        ])
      let expected = ["Result(List(Sample), Error(PostgresError))"]
      // Act
      let outcome =
        generate_file([input], "app/models/sample.gleam")
        |> map(fn(text) { all(expected, contains(text, _)) })
      // Assert
      outcome
      |> should
      |> be_equal(Ok(True))
      |> or_fail_with("Expected " <> "reads many without a type")
    }),
    it("returns the affected row count for none", fn() {
      // Arrange
      let input =
        Project(version, "app/models/sample", [
          #("find.sql", "-- returns: none\ndelete from users"),
        ])
      let expected = [
        "Result(Int, Error(PostgresError))",
        "affected(connection)",
      ]
      // Act
      let outcome =
        generate_file([input], "app/models/sample.gleam")
        |> map(fn(text) { all(expected, contains(text, _)) })
      // Assert
      outcome
      |> should
      |> be_equal(Ok(True))
      |> or_fail_with("Expected " <> "returns the affected row count for none")
    }),
  ])
}

fn refusal_tests(version: Int) {
  group("parse refusals", [
    it("refuses an unknown returns form", fn() {
      // Act
      let hints = refused(version, "-- a comment\n-- returns: all User")

      // Assert
      hints
      |> should
      |> be_equal(
        Error([
          Problem(
            "src/app/models/sample/find.sql",
            2,
            "'all' is not a returns form; write one, maybe, many or none",
          ),
        ]),
      )
      |> or_fail_with("Expected the unknown form")
    }),
    it("refuses a returns hint with three words", fn() {
      // Act
      let hints = refused(version, "-- returns: one User please")

      // Assert
      hints
      |> should
      |> be_equal(
        Error([
          Problem(
            "src/app/models/sample/find.sql",
            1,
            "'returns: one User please' is not a returns hint; write 'returns: one', 'maybe', 'many' or 'none', with a type name after it, for example 'returns: one User'",
          ),
        ]),
      )
      |> or_fail_with("Expected the malformed hint")
    }),
    it("refuses an empty returns hint", fn() {
      // Act
      let hints = refused(version, "-- returns:")

      // Assert
      hints
      |> should
      |> be_equal(
        Error([
          Problem(
            "src/app/models/sample/find.sql",
            1,
            "'returns: ' is not a returns hint; write 'returns: one', 'maybe', 'many' or 'none', with a type name after it, for example 'returns: one User'",
          ),
        ]),
      )
      |> or_fail_with("Expected the empty hint")
    }),
    it("refuses an unknown form before a type", fn() {
      // Act
      let hints = refused(version, "-- returns: some User")

      // Assert
      hints
      |> should
      |> be_equal(
        Error([
          Problem(
            "src/app/models/sample/find.sql",
            1,
            "'some' is not a returns form; write one, maybe, many or none",
          ),
        ]),
      )
      |> or_fail_with("Expected the unknown form")
    }),
    it("refuses a type name after none", fn() {
      // Act
      let hints = refused(version, "-- returns: none User")

      // Assert
      hints
      |> should
      |> be_equal(
        Error([
          Problem(
            "src/app/models/sample/find.sql",
            1,
            "'returns: none' takes no type name",
          ),
        ]),
      )
      |> or_fail_with("Expected the refused type of none")
    }),
    it("refuses a type name in lowercase", fn() {
      // Act
      let hints = refused(version, "-- returns: one user")

      // Assert
      hints
      |> should
      |> be_equal(
        Error([
          Problem(
            "src/app/models/sample/find.sql",
            1,
            "'user' is not a type name; a type name starts with a capital letter and has only letters and digits, for example User",
          ),
        ]),
      )
      |> or_fail_with("Expected the refused type name")
    }),
    it("refuses a type with an empty name", fn() {
      // Act
      let hints = refused(version, "-- returns: one app/models/user.")

      // Assert
      hints
      |> should
      |> be_equal(
        Error([
          Problem(
            "src/app/models/sample/find.sql",
            1,
            "'app/models/user.' is not a type name; a type name starts with a capital letter and has only letters and digits, for example User",
          ),
        ]),
      )
      |> or_fail_with("Expected the refused type name")
    }),
    it("refuses a module path that is not a Gleam module", fn() {
      // Act
      let hints = refused(version, "-- returns: many App/models/user.User")

      // Assert
      hints
      |> should
      |> be_equal(
        Error([
          Problem(
            "src/app/models/sample/find.sql",
            1,
            "'App/models/user.User' is not a type name; a type of another model is its module and its type, for example app/models/user.User",
          ),
        ]),
      )
      |> or_fail_with("Expected the refused module path")
    }),
    it("refuses a second returns hint", fn() {
      // Act
      let hints = refused(version, "-- returns: one\n-- returns: many")

      // Assert
      hints
      |> should
      |> be_equal(
        Error([
          Problem(
            "src/app/models/sample/find.sql",
            2,
            "a second 'returns' hint; the first one is on line 1",
          ),
        ]),
      )
      |> or_fail_with("Expected the second hint to be refused")
    }),
    it("refuses the old not found hint", fn() {
      // Act
      let hints =
        refused(version, "-- returns: one\n-- not found: No such user")

      // Assert
      hints
      |> should
      |> be_equal(
        Error([
          Problem(
            "src/app/models/sample/find.sql",
            2,
            "the 'not found' hint is gone: no row gives dream_errors.NotFound; remove this line and write the text for the user where the app maps dream_errors.NotFound",
          ),
        ]),
      )
      |> or_fail_with("Expected the refused not found hint")
    }),
    it("refuses the old unique hint with a message", fn() {
      // Act
      let hints =
        refused(version, "-- unique users_email_key: Email already taken")

      // Assert
      hints
      |> should
      |> be_equal(
        Error([
          Problem(
            "src/app/models/sample/find.sql",
            1,
            "'unique users_email_key: Email already taken' is the old form of the unique hint, and a hint holds no message now; write 'unique: users_email_key' and write the text for the user where the app maps dream_errors.Conflict",
          ),
        ]),
      )
      |> or_fail_with("Expected the refused old unique hint")
    }),
    it("refuses the old unique hint without a message", fn() {
      // Act
      let hints = refused(version, "-- unique  a_key :")

      // Assert
      hints
      |> should
      |> be_equal(
        Error([
          Problem(
            "src/app/models/sample/find.sql",
            1,
            "'unique  a_key:' is the old form of the unique hint, and a hint holds no message now; write 'unique: a_key' and write the text for the user where the app maps dream_errors.Conflict",
          ),
        ]),
      )
      |> or_fail_with("Expected the refused old unique hint")
    }),
    it("refuses a unique hint without a constraint", fn() {
      // Act
      let hints = refused(version, "-- unique: , ")

      // Assert
      hints
      |> should
      |> be_equal(
        Error([
          Problem(
            "src/app/models/sample/find.sql",
            1,
            "the 'unique' hint names no constraint; write 'unique: <constraint>', for example 'unique: users_email_key'",
          ),
        ]),
      )
      |> or_fail_with("Expected the refused unique hint")
    }),
    it("refuses one constraint in two unique hints", fn() {
      // Act
      let hints = refused(version, "-- unique: a_key\n-- unique: b_key, a_key")

      // Assert
      hints
      |> should
      |> be_equal(
        Error([
          Problem(
            "src/app/models/sample/find.sql",
            2,
            "the constraint 'a_key' is in a 'unique' hint a second time; the first one is on line 1",
          ),
        ]),
      )
      |> or_fail_with("Expected the second name to be refused")
    }),
  ])
}

fn name_tests(version: Int) {
  group("names and return forms", [
    it("declares a local type", fn() {
      // Arrange
      let input =
        Project(version, "app/models/sample", [
          #("find.sql", "-- returns: one User\nselect id, email from users"),
        ])
      let expected = ["pub type User {", "Result(User, Error(PostgresError))"]
      // Act
      let outcome =
        generate_file([input], "app/models/sample.gleam")
        |> map(fn(text) { all(expected, contains(text, _)) })
      // Assert
      outcome
      |> should
      |> be_equal(Ok(True))
      |> or_fail_with("Expected " <> "declares a local type")
    }),
    it("imports a type from another model", fn() {
      // Arrange
      let input =
        Project(version, "app/models/sample", [
          #(
            "find.sql",
            "-- returns: one app/models/user.User\nselect id, email from users",
          ),
        ])
      let expected = [
        "import app/models/user.{type User, User}",
        "Result(User, Error(PostgresError))",
      ]
      // Act
      let outcome =
        generate_file(
          [
            input,
            Project(version, "app/models/user", [
              #("list.sql", "select id, email from users"),
            ]),
          ],
          "app/models/sample.gleam",
        )
        |> map(fn(text) { all(expected, contains(text, _)) })
      // Assert
      outcome
      |> should
      |> be_equal(Ok(True))
      |> or_fail_with("Expected " <> "imports a type from another model")
    }),
    it("names one in the missing columns error", fn() {
      // Arrange
      let sql = "-- returns: one\ndelete from users"
      // Act
      let outcome = refused(version, sql)
      // Assert
      outcome
      |> should
      |> be_equal(
        Error([
          Problem(
            "src/app/models/sample/find.sql",
            1,
            "'returns: one' needs result columns, and the statement returns none; write 'returns: none'",
          ),
        ]),
      )
      |> or_fail_with("Expected the hint diagnostic")
    }),
    it("names maybe in the missing columns error", fn() {
      // Arrange
      let sql = "-- returns: maybe\ndelete from users"
      // Act
      let outcome = refused(version, sql)
      // Assert
      outcome
      |> should
      |> be_equal(
        Error([
          Problem(
            "src/app/models/sample/find.sql",
            1,
            "'returns: maybe' needs result columns, and the statement returns none; write 'returns: none'",
          ),
        ]),
      )
      |> or_fail_with("Expected the hint diagnostic")
    }),
    it("names many in the missing columns error", fn() {
      // Arrange
      let sql = "-- returns: many\ndelete from users"
      // Act
      let outcome = refused(version, sql)
      // Assert
      outcome
      |> should
      |> be_equal(
        Error([
          Problem(
            "src/app/models/sample/find.sql",
            1,
            "'returns: many' needs result columns, and the statement returns none; write 'returns: none'",
          ),
        ]),
      )
      |> or_fail_with("Expected the hint diagnostic")
    }),
    it("names none in the unexpected columns error", fn() {
      // Arrange
      let sql = "-- returns: none\nselect id from users"
      // Act
      let outcome = refused(version, sql)
      // Assert
      outcome
      |> should
      |> be_equal(
        Error([
          Problem(
            "src/app/models/sample/find.sql",
            1,
            "'returns: none', and the statement returns the columns id; remove the columns or write another returns form",
          ),
        ]),
      )
      |> or_fail_with("Expected the hint diagnostic")
    }),
    it("refuses a missing type after a module", fn() {
      // Arrange
      let sql = "-- returns: one app/models/user.\nselect id from users"
      // Act
      let outcome = refused(version, sql)
      // Assert
      outcome
      |> should
      |> be_equal(
        Error([
          Problem(
            "src/app/models/sample/find.sql",
            1,
            "'app/models/user.' is not a type name; a type name starts with a capital letter and has only letters and digits, for example User",
          ),
        ]),
      )
      |> or_fail_with("Expected the hint diagnostic")
    }),
    it("accepts snake case and digits in a module name", fn() {
      // Arrange
      let input =
        Project(version, "app/models/sample", [
          #(
            "find.sql",
            "-- returns: one app/models/user_2.User\nselect id from users",
          ),
        ])
      let expected = ["import app/models/user_2.{type User, User}"]
      // Act
      let outcome =
        generate_file(
          [
            input,
            Project(version, "app/models/user_2", [
              #("list.sql", "-- returns: many User\nselect id from users"),
            ]),
          ],
          "app/models/sample.gleam",
        )
        |> map(fn(text) { all(expected, contains(text, _)) })
      // Assert
      outcome
      |> should
      |> be_equal(Ok(True))
      |> or_fail_with(
        "Expected " <> "accepts snake case and digits in a module name",
      )
    }),
    it("refuses an empty path segment", fn() {
      // Arrange
      let sql = "-- returns: one app//user.User\nselect id from users"
      // Act
      let outcome = refused(version, sql)
      // Assert
      outcome
      |> should
      |> be_equal(
        Error([
          Problem(
            "src/app/models/sample/find.sql",
            1,
            "'app//user.User' is not a type name; a type of another model is its module and its type, for example app/models/user.User",
          ),
        ]),
      )
      |> or_fail_with("Expected the hint diagnostic")
    }),
  ])
}
