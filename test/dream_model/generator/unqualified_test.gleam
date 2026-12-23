//// Check imports in complete generated files, including string literals,
//// field names, model references and conflicting names in both orders.

import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/project.{Project, generate_file, generate_model}
import gleam/list.{filter}
import gleam/result.{map}
import gleam/string.{contains, replace}

pub fn tests(version: Int) -> TestSuite {
  describe("Imports in generated code", [
    import_case(
      version,
      "types precede values",
      "find.sql",
      "-- returns: one\nselect count(*) as total from users",
      [
        "import dream_postgres/boot_check.{type QueryCheck, SchemaFingerprint, query_check,}",
        "import dream_postgres/query.{named, one, query}",
        "query(\"select count(*) as total from users\")",
      ],
      ["query.query("],
    ),
    import_case(
      version,
      "a parameter owns its name",
      "by_id.sql",
      "-- params: int\n-- returns: one\nselect count(*) as total from users where id = $1",
      [
        "parameter(codec.int, int)",
        "import dream_postgres/codec.{get_codec_placeholder}",
      ],
      ["import dream_postgres/codec.{int}"],
    ),
    import_case(
      version,
      "an unambiguous name imports bare",
      "plain.sql",
      "-- returns: one\nselect count(*) as total from users",
      ["import dream_postgres/codec.{int}", "one(single(int), connection)"],
      ["codec.int"],
    ),
    import_case(
      version,
      "enum and codec in result order",
      "both.sql",
      "-- returns: many Pair\nselect null::mood as feeling, null::int as amount",
      [
        "import app/models/database_types.{type Mood, mood_codec}",
        "nullable(mood_codec())",
        "nullable(int)",
      ],
      ["database_types.Mood"],
    ),
    import_case(
      version,
      "codec and enum in reverse result order",
      "reverse.sql",
      "-- returns: many Pair\nselect null::int as amount, null::mood as feeling",
      [
        "import app/models/database_types.{type Mood, mood_codec}",
        "nullable(mood_codec())",
        "nullable(int)",
      ],
      ["database_types.Mood"],
    ),
    import_case(
      version,
      "a prelude constructor does not hide a type import",
      "maybe_find.sql",
      "-- returns: maybe\nselect email from users",
      ["import dream_errors.{type Error}", "Error(PostgresError)"],
      ["dream_errors.Error"],
    ),
    import_case(
      version,
      "the local type keeps its name",
      "account.sql",
      "-- returns: many Account\nselect id, email from users",
      [
        "pub type Account",
        "Account(id: Int, email: String)",
        "connection: Connection",
      ],
      ["pool.Connection"],
    ),
    it("imports another model as a type and a constructor", fn() {
      // Arrange
      let user =
        Project(version, "app/models/user", [
          #("list.sql", "-- returns: many User\nselect id, email from users"),
        ])
      let other =
        Project(version, "app/models/other", [
          #(
            "find.sql",
            "-- returns: maybe app/models/user.User\nselect id, email from users",
          ),
        ])
      // Act
      let text = generate_file([user, other], "app/models/other.gleam")
      // Assert
      text
      |> map(contains(_, "import app/models/user.{type User, User}"))
      |> should
      |> be_equal(Ok(True))
      |> or_fail_with("Expected both namespaces")
    }),
    import_case(
      version,
      "quoted SQL strings do not introduce imports",
      "literal.sql",
      "-- returns: one\nselect 'query.query \"codec.int\" // row.column' as label",
      ["query.query \\\"codec.int\\\" // row.column"],
      ["import dream_postgres/codec.{int}"],
    ),
    import_case(
      version,
      "unused imports are left out",
      "drop_user.sql",
      "-- returns: none\ndelete from users",
      ["query(\"delete from users\")"],
      ["import gleam/option", "import app/models/database_types"],
    ),
    import_case(
      version,
      "SQL with a trailing comment stays intact",
      "comment.sql",
      "-- returns: one\nselect count(*) as total from users -- codec.int ..query",
      ["-- codec.int ..query", "single(int)"],
      ["query.query("],
    ),
  ])
}

fn import_case(
  version: Int,
  name: String,
  file: String,
  sql: String,
  required: List(String),
  forbidden: List(String),
) {
  it(name, fn() {
    // Arrange
    let model = Project(version, "app/models/sample", [#(file, sql)])
    // Act
    let generated = generate_model(model)
    // Assert
    generated
    |> map(fn(text) {
      let flat = replace(text, "\n", "") |> replace(" ", "")
      #(
        filter(required, fn(item) { !contains(flat, replace(item, " ", "")) }),
        filter(forbidden, contains(text, _)),
      )
    })
    |> should
    |> be_equal(Ok(#([], [])))
    |> or_fail_with("Expected the imports and SQL in the final Gleam module")
  })
}
