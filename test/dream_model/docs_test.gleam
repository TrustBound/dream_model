//// Tests for the SQL files that the guides show: each file of
//// `test/snippets/why_option` gives the NULL decisions and reasons that
//// docs/guides/why-option.md tells, on the attack database, and each file
//// of `test/snippets/types` gives the fields that docs/guides/types.md
//// tells, on the generator database.

import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{type UnitNode, describe, group, it}
import fixtures/attack_database.{database}
import fixtures/generator.{Outcome}
import fixtures/project.{Problem, Project, generate_model, run_explanation}
import fixtures/servers.{url}
import gleam/int.{to_string}
import gleam/list.{filter}
import gleam/result.{replace}
import gleam/string.{contains}
import simplifile.{read}

const why_option_folder = "test/snippets/why_option/"

const types_folder = "test/snippets/types/"

pub fn tests(version: Int) -> TestSuite {
  describe("the SQL files of the guides on PostgreSQL " <> to_string(version), [
    group(
      "why-option.md",
      why_option_cases(version)
        |> filter(fn(example) { version >= example.1 })
        |> list.map(why_option_test(version, _)),
    ),
    group("types.md", list.map(type_cases(), type_test(version, _))),
    group("hints.md", hint_tests(version)),
  ])
}

fn why_option_test(version: Int, example: #(String, Int, String)) -> UnitNode {
  let #(file, _minimum_version, report) = example
  it(file <> " gives the reasons of the guide", fn() {
    // Arrange
    let assert Ok(sql) = read(why_option_folder <> file)
    let query = Project(version, "app/models/sample", [#(file, sql)])
    let expected =
      "src/app/models/sample/"
      <> file
      <> "\n\n"
      <> report
      <> "\nNo files written.\n"

    // Act
    let actual = run_explanation(query, url(version, database()))

    // Assert
    actual
    |> should
    |> be_equal(Outcome(0, expected))
    |> or_fail_with("Expected the reasons of " <> file)
  })
}

/// Each example states the complete expected field and parameter list.
/// PostgreSQL 18 records a grouping set in the same way as an outer join.
fn why_option_cases(version: Int) -> List(#(String, Int, String)) {
  let grouping = case version >= 18 {
    True ->
      "  email      Option(String)\n             public.users.email is declared NOT NULL, but an outer join or grouping set can omit its value.\n  total      Int\n             count(...) never returns NULL.\n"
    False ->
      "  email      Option(String)\n             a grouping set can empty it.\n  total      Int\n             count(...) never returns NULL.\n"
  }
  [
    #(
      "column_allows_null.sql",
      16,
      "  id         Int\n             public.users.id is declared NOT NULL.\n  nickname   Option(String)\n             public.users.nickname allows NULL.\n",
    ),
    #(
      "outer_join.sql",
      16,
      "  email      String\n             public.users.email is declared NOT NULL.\n  title      Option(String)\n             public.posts.title is declared NOT NULL, but the LEFT JOIN can leave this side without a matching row.\n",
    ),
    #("grouping_set.sql", 16, grouping),
    #(
      "computed_value.sql",
      16,
      "  low        Option(String)\n             computed value (funcexpr).\n",
    ),
    #(
      "whole_row.sql",
      16,
      "  u          Option(database_types.Users)\n             whole-row value.\n",
    ),
    #(
      "materialized_view.sql",
      16,
      "  email      Option(String)\n             relation kind m does not enforce NOT NULL.\n",
    ),
    #(
      "recursive_cte.sql",
      16,
      "  e          Option(String)\n             recursive CTE.\n",
    ),
    #(
      "values_list.sql",
      16,
      "  a          Option(Int)\n             values result.\n",
    ),
    #(
      "child_table.sql",
      18,
      "  label      Option(String)\n             a child table allows NULL in this column.\n",
    ),
    #(
      "not_valid.sql",
      18,
      "  code       Option(String)\n             NOT NULL constraint is NOT VALID, old rows may be NULL.\n",
    ),
    #(
      "returning_old_new.sql",
      18,
      "  prior_email Option(String)\n             RETURNING OLD/NEW is NULL for some rows.\n  current_email String\n             public.users.email is declared NOT NULL.\n  $1 id      Int\n             column is NOT NULL.\n  $2 email   String\n             column is NOT NULL.\n",
    ),
    #(
      "merge_not_matched.sql",
      17,
      "  email      String\n             public.users.email is declared NOT NULL.\n  title      Option(String)\n             MERGE ... NOT MATCHED BY SOURCE leaves source columns NULL.\n",
    ),
    #(
      "nullable_hint.sql",
      16,
      "  email      Option(String)\n             nullable hint.\n",
    ),
    #(
      "parameter_store.sql",
      16,
      "  id         Int\n             public.contacts.id is declared NOT NULL.\n  $1 id      Int\n             column is NOT NULL.\n  $2 email   String\n             column's domain type is NOT NULL.\n  $3 note    Option(String)\n             stored straight into a nullable column.\n",
    ),
    #(
      "parameter_length.sql",
      16,
      "  id         Int\n             public.sized.id is declared NOT NULL.\n  $1 id      Int\n             column is NOT NULL.\n  $2 label   Option(String)\n             stored straight into a nullable column.\n",
    ),
    #(
      "parameter_hint.sql",
      16,
      "  id         Int\n             public.users.id is declared NOT NULL.\n  $1 limit   Option(Int)\n             params hint.\n",
    ),
    #(
      "parameter_compared.sql",
      16,
      "  id         Int\n             public.users.id is declared NOT NULL.\n  $1 email   String\n             required.\n",
    ),
    #(
      "parameter_also_used.sql",
      16,
      "  id         Int\n             public.users.id is declared NOT NULL.\n  $1 nickname String\n             also used outside a column store.\n",
    ),
    #(
      "parameter_domain_check.sql",
      16,
      "  id         Int\n             public.domain_targets.id is declared NOT NULL.\n  $1 id      Int\n             column is NOT NULL.\n  $2 checked String\n             column's domain has a CHECK constraint that may reject NULL.\n  $3 plain   Option(String)\n             stored straight into a nullable column.\n",
    ),
    #(
      "parameter_check.sql",
      16,
      "  id         Int\n             public.checked.id is declared NOT NULL.\n  $1 id      Int\n             column is NOT NULL.\n  $2 code    String\n             a CHECK constraint on this column may reject NULL.\n",
    ),
    #(
      "parameter_partition.sql",
      16,
      "  id         Int\n             public.events.id is declared NOT NULL.\n  $1 id      Int\n             column is NOT NULL.\n  $2 kind    String\n             column is NOT NULL.\n  $3 payload String\n             a partition or child table makes this column NOT NULL.\n",
    ),
    #(
      "parameter_partition_check.sql",
      16,
      "  id         Int\n             public.measures.id is declared NOT NULL.\n  $1 id      Int\n             column is NOT NULL.\n  $2 kind    String\n             column is NOT NULL.\n  $3 value   String\n             a CHECK constraint on a partition may reject NULL.\n",
    ),
    #(
      "parameter_trigger.sql",
      16,
      "  id         Int\n             public.users.id is declared NOT NULL.\n  $1 id      Int\n             column is NOT NULL.\n  $2 email   String\n             column is NOT NULL.\n  $3 nickname String\n             a BEFORE trigger on the table can reject any value.\n",
    ),
    #(
      "parameter_row_security.sql",
      16,
      "  id         Int\n             public.secured.id is declared NOT NULL.\n  $1 id      Int\n             column is NOT NULL.\n  $2 note    String\n             a row-level security policy can reject the row.\n",
    ),
    #(
      "parameter_rule.sql",
      16,
      "  id         Int\n             public.logged.id is declared NOT NULL.\n  $1 id      Int\n             a rule rewrites the statement into 2 queries, so every parameter is required.\n  $2 note    String\n             a rule rewrites the statement into 2 queries, so every parameter is required.\n",
    ),
    #(
      "parameter_cast_domain.sql",
      16,
      "  id         Int\n             public.notes.id is declared NOT NULL.\n  $1 id      Int\n             column is NOT NULL.\n  $2 plain_text String\n             the parameter is cast to a NOT NULL domain type.\n",
    ),
    #(
      "parameter_cast_domain_check.sql",
      16,
      "  id         Int\n             public.notes.id is declared NOT NULL.\n  $1 id      Int\n             column is NOT NULL.\n  $2 plain_text String\n             the parameter is cast to a domain type with a CHECK constraint that may reject NULL.\n",
    ),
    #(
      "parameter_generated.sql",
      16,
      "  id         Int\n             public.gen_from.id is declared NOT NULL.\n  $1 id      Int\n             column is NOT NULL.\n  $2 a       String\n             a generated column is computed from this column and may reject NULL.\n",
    ),
    #(
      "parameter_partition_key.sql",
      16,
      "  id         Int\n             public.keyed.id is declared NOT NULL.\n  $1 id      Int\n             column is NOT NULL.\n  $2 kind    String\n             the column is in a partition key, and a NULL may find no partition.\n",
    ),
    #(
      "parameter_check_option.sql",
      16,
      "  id         Int\n             public.wco_view.id is declared NOT NULL.\n  $1 id      Int\n             column is NOT NULL.\n  $2 note    String\n             a view's WITH CHECK OPTION may reject the row.\n",
    ),
    #(
      "parameter_view_trigger.sql",
      16,
      "  id         Option(Int)\n             relation kind v does not enforce NOT NULL.\n  $1 id      Int\n             the statement writes into relation kind v (a view with an INSTEAD OF trigger or a foreign table), which may reject NULL.\n  $2 note    String\n             the statement writes into relation kind v (a view with an INSTEAD OF trigger or a foreign table), which may reject NULL.\n",
    ),
    #(
      "parameter_whole_row_check.sql",
      16,
      "  id         Int\n             public.whole_checked.id is declared NOT NULL.\n  $1 id      Int\n             column is NOT NULL.\n  $2 note    String\n             a CHECK constraint on this column may reject NULL.\n",
    ),
    #(
      "foreign_child.sql",
      16,
      "  id         Option(Int)\n             relation kind f does not enforce NOT NULL.\n",
    ),
  ]
}

fn type_test(version: Int, example: #(String, String)) -> UnitNode {
  let #(file, expected) = example
  it(file <> " gives the fields of the guide", fn() {
    // Arrange
    let assert Ok(sql) = read(types_folder <> file)
    let unit = Project(version, "app/models/sample", [#(file, sql)])
    // Act
    let fields = generate_model(unit) |> result.map(contains(_, expected))
    // Assert
    fields
    |> should
    |> be_equal(Ok(True))
    |> or_fail_with("Expected the generated record " <> expected)
  })
}

fn type_cases() -> List(#(String, String)) {
  [
    #("finite_rows.sql", "Sample(id: Int, happened_at: Option(Timestamp))"),
    #("time_as_text.sql", "Sample(id: Int, happened_at: Option(String))"),
    #("cube_as_text.sql", "Sample(id: Int, shape: Option(String))"),
  ]
}

const hints_folder = "test/snippets/hints/"

/// Each SQL file of hints.md that dream_model refuses, with the problems
/// of the guide.
fn hint_tests(version: Int) -> List(UnitNode) {
  [
    it("reserved_type.sql gives the refusal of the guide", fn() {
      // Arrange
      let file = "src/app/models/user/find.sql"
      let assert Ok(sql) = read(hints_folder <> "reserved_type.sql")
      let project = Project(version, "app/models/user", [#("find.sql", sql)])

      // Act
      let rendered = generate_model(project)

      // Assert
      rendered
      |> should
      |> be_equal(
        Error([
          Problem(
            file,
            1,
            "the type name 'Error' is a type or a constructor of the Gleam prelude or of an import of the generated module; write another type name in the 'returns' hint, for example 'returns: one ErrorRow', or rename the model folder",
          ),
        ]),
      )
      |> or_fail_with("Expected the refusal of reserved_type.sql")
    }),
    it("reserved_parameter.sql gives the refusal of the guide", fn() {
      // Arrange
      let file = "src/app/models/user/after.sql"
      let assert Ok(sql) = read(hints_folder <> "reserved_parameter.sql")
      let project = Project(version, "app/models/user", [#("after.sql", sql)])

      // Act
      let found = generate_model(project)

      // Assert
      found
      |> replace(Nil)
      |> should
      |> be_equal(
        Error([
          Problem(
            file,
            2,
            "the parameter name 'connection' is a name that the generated function uses itself: its connection; choose another name",
          ),
        ]),
      )
      |> or_fail_with("Expected the refusal of reserved_parameter.sql")
    }),
  ]
}
