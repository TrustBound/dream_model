//// Verify the types, codecs and refusal messages that an app receives
//// from the generator. The only inputs are SQL and the project database.

import dream_postgres/codec.{int}
import dream_postgres/query.{one, query}
import dream_postgres/row.{single}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/model_database.{database}
import fixtures/project.{
  type Project, Project, generate_file, generate_model, get_problems,
  run_project_at,
}
import fixtures/servers.{close, connect}
import fixtures/standard_types.{base_cases, structured_cases}
import fixtures/tree_server.{ColumnType, with_endpoint}
import gleam/list.{append, filter, map}
import gleam/result
import gleam/string.{contains, replace}

pub fn tests(version: Int) -> TestSuite {
  describe("Generated PostgreSQL types", [
    group("base types", map(base_cases, type_case(version, _))),
    group("structured types", map(structured_cases, type_case(version, _))),
    text_tests(version),
    refusal_tests(version),
  ])
}

const errors = [
  #(
    "null::cube",
    "the column 'x' has the PostgreSQL type cube of the extension cube, which dream_model does not support; cast it in the SQL to a supported type, for example x::text",
  ),
  #(
    "null::record",
    "the column 'x' is an anonymous record (the PostgreSQL type record): it has no field names and no fixed field types, so it has no Gleam type; select each field as its own column, or cast the row to a composite type, for example x::my_type",
  ),
  #(
    "null::\"9types\"",
    "the column 'x' has the PostgreSQL type \"9types\", whose name gives no Gleam type name; rename the type in snake case",
  ),
  #(
    "null::empty_enum",
    "the column 'x' has the enum empty_enum, which has no labels, and a Gleam type needs at least one constructor; add a label to the enum",
  ),
  #(
    "null::bad_label",
    "the column 'x' has the enum bad_label, whose label '1st' gives no Gleam name; rename the label so that it starts with a letter, for example with ALTER TYPE ... RENAME VALUE",
  ),
  #(
    "null::bad_label[]",
    "the column 'x' has the enum bad_label, whose label '1st' gives no Gleam name; rename the label so that it starts with a letter, for example with ALTER TYPE ... RENAME VALUE",
  ),
  #(
    "null::same_label",
    "the column 'x' has the enum same_label, whose labels 'in progress' and 'in_progress' both give the Gleam name InProgress; rename one of the labels",
  ),
  #(
    "null::bad_field",
    "the column 'x' has the composite type bad_field, whose field '1x' gives no Gleam name; rename the field",
  ),
  #(
    "null::same_field",
    "the column 'x' has the composite type same_field, whose fields 'aB' and 'a_b' give the same Gleam name; rename one of the fields",
  ),
  #(
    "null::regclass",
    "the column 'x' has the PostgreSQL type regclass, which dream_model does not support; cast it in the SQL to a supported type, for example x::text",
  ),
  #(
    "null::regclass[]",
    "the column 'x' has the PostgreSQL type regclass[], which dream_model does not support; cast it in the SQL to a supported type, for example x::text",
  ),
  #(
    "null::void",
    "the column 'x' has the PostgreSQL type void, which dream_model does not support; cast it in the SQL to a supported type, for example x::text",
  ),
  #(
    "null::pg_snapshot",
    "the column 'x' has the PostgreSQL type pg_snapshot, which dream_model does not support; cast it in the SQL to a supported type, for example x::text",
  ),
  #(
    "null::cube_field",
    "the column 'x' has the composite type cube_field, whose field 'shape' has the PostgreSQL type cube of the extension cube, which dream_model does not support; cast it in the SQL to a supported type, for example x.shape::text",
  ),
]

fn project(version: Int, sql: String) -> Project {
  Project(version, "app/models/sample", [
    #("find.sql", "-- returns: one Sample\n" <> sql),
  ])
}

fn type_case(version: Int, example: #(String, String, String)) {
  let #(name, field, codec_name) = example
  it("reads " <> name <> " as " <> field <> " with " <> codec_name, fn() {
    // Arrange
    let model = project(version, "select null::" <> name <> " as x")
    // Act
    let text = generate_model(model)
    // Assert
    text
    |> result.map(
      find_missing(_, [
        "x: Option(" <> field <> ")",
        "use x <- column(nullable(" <> codec_name <> "))",
      ]),
    )
    |> should
    |> be_equal(Ok([]))
    |> or_fail_with("Expected the generated field and row decoder for " <> name)
  })
}

fn find_missing(text: String, expected: List(String)) -> List(String) {
  let flat = text |> replace("\n", "") |> replace(" ", "") |> replace(",)", ")")
  filter(expected, fn(item) { !contains(flat, replace(item, " ", "")) })
}

fn text_tests(version: Int) {
  group("generated signatures, codecs and fingerprints", [
    fragment_case(
      version,
      "the parameter omits nullable array elements",
      "-- params: items\nselect $1::mood[] as x",
      [
        "items: List(Mood)",
        "parameter(array(mood_codec()),items)",
        "column(nullable(array(nullable(mood_codec()))))",
      ],
    ),
    fragment_case(
      version,
      "a parameter can allow nullable elements",
      "-- params: items\n-- nullable elements: items\nselect $1::int[] as x",
      ["items: List(Option(Int))", "parameter(array(nullable(int)), items)"],
    ),
    fragment_case(
      version,
      "a result can promise non-null elements",
      "-- not null elements: x\nselect null::int[] as x",
      ["x: Option(List(Int))", "column(nullable(array(int)))"],
    ),
    fragment_case(
      version,
      "optional codecs wrap a nullable value only",
      "select email, nickname from users",
      [
        "email: String",
        "nickname: Option(String)",
        "column(text)",
        "column(nullable(text))",
      ],
    ),
    fragment_case(
      version,
      "standard type imports",
      "select null::date as day, null::uuid as id, null::hstore as tags",
      [
        "import gleam/time/calendar.{type Date}",
        "import dream_uuid.{type Uuid}",
        "import gleam/dict.{type Dict}",
        "types: []",
      ],
    ),
    fragment_case(
      version,
      "the schema fingerprint excludes built-in ranges and multiranges",
      "select null::int4range as span, null::int4multirange as spans",
      ["types: []"],
    ),
    fragment_case(
      version,
      "custom ranges and nested types in the schema fingerprint",
      "select null::nested_place[] as x,null::mood_domain as y,null::float_range as span,null::float_multirange as spans",
      [
        "\"public.address\"",
        "\"public.float_multirange\"",
        "\"public.float_range\"",
        "\"public.mood\"",
        "\"public.nested_place\"",
        "\"public.place\"",
      ],
    ),
    definition_case(
      version,
      "nested types and codecs have local names",
      "nested_place",
      [
        "pub type Address",
        "street: Option(String)",
        "pub type Place",
        "tags: Option(List(Option(String)))",
        "home: Option(Address)",
        "feeling: Option(Mood)",
        "column(nullable(address_codec()))",
        "column(nullable(mood_codec()))",
        "places: Option(List(Option(Place)))",
        "pub fn nested_place_codec()",
        "Happy",
        "Sad",
      ],
    ),
    definition_case(version, "multi-word codec and enum labels", "invite_role", [
      "pub type InviteRole",
      "Owner",
      "Guest",
      "pub fn invite_role_codec()",
    ]),
    definition_case(
      version,
      "a table row contains its four catalog fields",
      "users",
      [
        "id: Option(Int)",
        "email: Option(String)",
        "nickname: Option(String)",
        "created_at: Option(Timestamp)",
      ],
    ),
    definition_case(version, "a field named decode", "decode_field", [
      "decode: Option(Int)",
    ]),
    definition_case(version, "an extension inside a composite", "vector_field", [
      "embedding: Option(Vector)",
    ]),
  ])
}

fn fragment_case(
  version: Int,
  title: String,
  sql: String,
  expected: List(String),
) {
  it(title, fn() {
    // Arrange
    let model = project(version, sql)
    // Act
    let output = generate_model(model)
    // Assert
    output
    |> result.map(find_missing(_, expected))
    |> should
    |> be_equal(Ok([]))
    |> or_fail_with("Expected the generated model fragments")
  })
}

fn definition_case(
  version: Int,
  title: String,
  name: String,
  expected: List(String),
) {
  it(title, fn() {
    // Arrange
    let model = project(version, "select null::" <> name <> " as x")
    // Act
    let output = generate_file([model], "app/models/database_types.gleam")
    // Assert
    output
    |> result.map(find_missing(_, expected))
    |> should
    |> be_equal(Ok([]))
    |> or_fail_with("Expected the local type definitions")
  })
}

fn refusal_tests(version: Int) {
  group(
    "refusals",
    append(map(errors, refusal_case(version, _)), [
      it("reports an unsupported input type with cast instructions", fn() {
        // Arrange
        let model =
          project(version, "-- params: key\nselect $1::regclass::text as x")
        // Act
        let problems = get_problems([model]) |> map(fn(item) { item.message })
        // Assert
        problems
        |> should
        |> be_equal([
          "the parameter $1 has the PostgreSQL type regclass, which dream_model does not support; cast it in the SQL from a supported type, for example $1::text::regclass",
        ])
        |> or_fail_with("Expected a cast from a supported input")
      }),
      it("refuses a citext from another schema", fn() {
        // Arrange
        let connection = connect(version, database())
        let assert Ok(oid) =
          query(
            "select oid from pg_type where typname = 'citext' and typnamespace = 'archive'::regnamespace",
          )
          |> one(single(int), connection)
        close(connection)
        // Act
        let message = read_unknown_type(version, oid)
        // Assert
        message
        |> should
        |> be_equal(
          "the column 'model_probe' has the PostgreSQL type archive.citext, which dream_model does not support; cast it in the SQL to a supported type, for example model_probe::text",
        )
        |> or_fail_with("Expected a qualified shell type")
      }),
      it("reports the missing OID of a type dropped after Describe", fn() {
        // Arrange
        let oid = 999_999
        // Act
        let message = read_unknown_type(version, oid)
        // Assert
        message
        |> should
        |> be_equal(
          "the column 'model_probe' has the PostgreSQL type the type with oid 999999, which dream_model does not support; cast it in the SQL to a supported type, for example model_probe::text",
        )
        |> or_fail_with("Expected an unknown OID")
      }),
    ]),
  )
}

fn read_unknown_type(version: Int, oid: Int) -> String {
  use url, _ <- with_endpoint(version, database(), "", ColumnType(oid))
  let model = project(version, "select null::int as model_probe")
  let assert Error([problem]) =
    run_project_at([model], model.module <> ".gleam", url)
  problem.message
}

fn refusal_case(version: Int, example: #(String, String)) {
  let #(expression, expected) = example
  it("explains " <> expression, fn() {
    // Arrange
    let model = project(version, "select " <> expression <> " as x")
    // Act
    let problems = get_problems([model]) |> map(fn(item) { item.message })
    // Assert
    problems
    |> should
    |> be_equal([expected])
    |> or_fail_with("Expected the full refusal and remediation")
  })
}
