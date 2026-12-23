//// Tests for `dream_model/internal/generator/database_types`, with SQL files
//// analyzed on the generator database. The end-to-end tests compare the
//// whole formatted module of the app; these tests check the refusals, the
//// notes and single parts.

import dream_postgres/boot_check.{load_schema_fingerprint}
import dream_test/matchers.{be_equal, contain_string, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/model_database.{database}
import fixtures/project.{
  type Project, Problem, Project, generate_file, run_project,
}
import fixtures/servers.{close, connect}
import gleam/int.{to_string}
import gleam/list.{filter, index_map, last, map}
import gleam/option.{None, Some}
import gleam/result.{unwrap}
import gleam/string.{contains, drop_start, replace, split, starts_with}

pub fn tests(version: Int) -> TestSuite {
  describe("dream_model/internal/generator/database_types", [
    it("renders nothing for models that use no enum or composite type", fn() {
      // Arrange
      let unit =
        make_unit(version, "src/app/models/user", ["select id from users"])

      // Act
      let found = run_project([unit], types_file)

      // Assert
      found
      |> should
      |> be_equal(Ok(None))
      |> or_fail_with("Expected no module")
    }),
    it("keeps the PostgreSQL enum order when labels sort differently", fn() {
      // Arrange
      let unit =
        make_unit(version, "src/app/models/user", [
          "-- returns: many Roles\nselect null::invite_role as invitation, null::membership_role as membership",
        ])

      // Act
      let text = get_text(unit)

      // Assert
      text
      |> should
      |> contain_string(
        "enum(\"invite_role\", #(InviteRoleOwner, \"owner\"), [#(Guest, \"guest\")])",
      )
      |> or_fail_with("The declared owner label must precede guest")
    }),
    it("used_types lists each type one time, sorted by the Gleam name", fn() {
      // Arrange
      let unit =
        make_unit(version, "src/app/models/user", [
          "-- returns: many Location\nselect null::place as place",
          "-- returns: many Feeling\nselect null::mood as feeling",
        ])

      // Act
      let found =
        get_text(unit)
        |> split("\n")
        |> filter(starts_with(_, "pub type "))
        |> map(extract_type_name)

      // Assert
      found
      |> should
      |> be_equal(["Address", "Mood", "Place"])
      |> or_fail_with("Expected Address, Mood and Place")
    }),
    it("used_types finds the types of parameters", fn() {
      // Arrange
      let unit =
        make_unit(version, "src/app/models/user", [
          "-- returns: none\n-- params: feeling\nupdate samples set feeling = $1",
        ])

      // Act
      let text = get_text(unit)
      let found =
        contains(text, "pub type Mood {")
        && contains(
          text,
          "enum(\"mood\", #(Happy, \"happy\"), [#(Sad, \"sad\")])",
        )

      // Assert
      found
      |> should
      |> be_equal(True)
      |> or_fail_with("Expected the enum of the parameter")
    }),
    it(
      "relations lists the tables that use a type and each composite type",
      fn() {
        // Arrange
        let unit =
          make_unit(version, "src/app/models/user", [
            "-- returns: many Feeling\nselect feeling from samples",
            "-- returns: many Account\nselect id from users",
            "-- returns: many Home\nselect null::address as home",
          ])

        // Act
        let found =
          contains(
            get_text(unit),
            "tables: [\"public.address\", \"public.samples\"]",
          )

        // Assert
        found
        |> should
        |> be_equal(True)
        |> or_fail_with("Expected the composite type and the table of samples")
      },
    ),
    it("writes the module of one enum in the folder src", fn() {
      // Arrange
      let unit =
        make_unit(version, "src/models", ["select null::spot_to_string as spot"])

      // Act
      let found = run_project([unit], "database_types.gleam")

      // Assert
      found
      |> result.map(option.map(_, fn(module) { module.text }))
      |> should
      |> be_equal(
        Ok(Some(replace(spot_module, "EXPECTED_HASH", get_spot_hash(version)))),
      )
      |> or_fail_with("Expected the module of spot_to_string")
    }),
    it("writes a composite type with no fields", fn() {
      // Arrange
      let unit =
        make_unit(version, "src/app/models/user", [
          "select null::nothing as nothing",
        ])

      // Act
      let found = run_project([unit], types_file)

      // Assert
      found
      |> result.map(option.map(_, fn(module) { last_part(module.text) }))
      |> should
      |> be_equal(
        Ok(Some(
          "fn get_nothing_fields(_value: Nothing) -> List(Field) {\n  []\n}\n",
        )),
      )
      |> or_fail_with("Expected a codec that writes no fields")
    }),
    it(
      "writes the codec of each composite type, with its fields in order",
      fn() {
        // Arrange
        let unit =
          make_unit(version, "src/app/models/user", [
            "select null::nested_place as here, null::nothing as nothing",
          ])

        // Act
        let found = run_project([unit], types_file)

        // Assert
        found
        |> result.map(
          option.map(_, fn(module) { codec_functions(module.text) }),
        )
        |> should
        |> be_equal(
          Ok(
            Some([
              "/// The codec of the composite type address. It reads and writes the fields in the order of the type.\n///\n/// ```gleam\n/// import app/models/database_types.{address_codec}\n///\n/// pub fn example() {\n///   address_codec()\n/// }\n/// ```\npub fn address_codec() -> Codec(Address) {\n  composite(\n    \"address\",\n    read: {\n      use street <- column(nullable(text))\n      use city <- column(nullable(text))\n      use zip <- column(nullable(text))\n      row(Address(street:, city:, zip:))\n    },\n    write: get_address_fields,\n    placeholder: Address(street: None, city: None, zip: None),\n  )\n}",
              "/// The codec of the composite type nested_place. It reads and writes the fields in the order of the type.\n///\n/// ```gleam\n/// import app/models/database_types.{nested_place_codec}\n///\n/// pub fn example() {\n///   nested_place_codec()\n/// }\n/// ```\npub fn nested_place_codec() -> Codec(NestedPlace) {\n  composite(\n    \"nested_place\",\n    read: {\n      use place <- column(nullable(place_codec()))\n      use places <- column(nullable(array(nullable(place_codec()))))\n      row(NestedPlace(place:, places:))\n    },\n    write: get_nested_place_fields,\n    placeholder: NestedPlace(place: None, places: None),\n  )\n}",
              "/// The codec of the composite type place. It reads and writes the fields in the order of the type.\n///\n/// ```gleam\n/// import app/models/database_types.{place_codec}\n///\n/// pub fn example() {\n///   place_codec()\n/// }\n/// ```\npub fn place_codec() -> Codec(Place) {\n  composite(\n    \"place\",\n    read: {\n      use name <- column(nullable(text))\n      use home <- column(nullable(address_codec()))\n      use feeling <- column(nullable(mood_codec()))\n      use tags <- column(nullable(array(nullable(text))))\n      use spot <- column(nullable(point))\n      use amount <- column(nullable(numeric))\n      row(Place(name:, home:, feeling:, tags:, spot:, amount:))\n    },\n    write: get_place_fields,\n    placeholder: Place(\n      name: None,\n      home: None,\n      feeling: None,\n      tags: None,\n      spot: None,\n      amount: None,\n    ),\n  )\n}",
              "fn get_address_fields(value: Address) -> List(Field) {\n  [\n    field(nullable(text), value.street),\n    field(nullable(text), value.city),\n    field(nullable(text), value.zip),\n  ]\n}",
              "fn get_nested_place_fields(value: NestedPlace) -> List(Field) {\n  [\n    field(nullable(place_codec()), value.place),\n    field(nullable(array(nullable(place_codec()))), value.places),\n  ]\n}",
              "fn get_place_fields(value: Place) -> List(Field) {\n  [\n    field(nullable(text), value.name),\n    field(nullable(address_codec()), value.home),\n    field(nullable(mood_codec()), value.feeling),\n    field(nullable(array(nullable(text))), value.tags),\n    field(nullable(point), value.spot),\n    field(nullable(numeric), value.amount),\n  ]\n}\n",
            ]),
          ),
        )
        |> or_fail_with("Expected row.composite with the fields in order")
      },
    ),
    it("says which labels get the type name before their constructor", fn() {
      // Arrange
      let unit =
        make_unit(version, "src/app/models/user", [
          "select null::kind as kind, null::address as home",
        ])

      // Act
      let found = run_project([unit], types_file)

      // Assert
      found
      |> result.map(option.map(_, fn(module) { module.notes }))
      |> should
      |> be_equal(
        Ok(
          Some([
            "src/app/models/database_types.gleam: the label 'address' of the enum kind is the constructor KindAddress, because Address is the name of another constructor",
            "src/app/models/database_types.gleam: the label 'ok' of the enum kind is the constructor KindOk, because Ok is the name of another constructor",
          ]),
        ),
      )
      |> or_fail_with("Expected a note for address and for ok")
    }),
    it("refuses two types with one Gleam name", fn() {
      // Arrange
      let unit =
        make_unit(version, "src/app/models/user", [
          "select null::mood as a, null::archive.mood as b",
        ])

      // Act
      let found = run_project([unit], types_file)

      // Assert
      found
      |> should
      |> be_equal(
        Error([
          Problem(
            "src/app/models/user/q1.sql",
            1,
            "the types archive.mood and mood both give the Gleam type Mood; rename one of them",
          ),
        ]),
      )
      |> or_fail_with("Expected the refusal of the two Mood types")
    }),
    it("refuses a type name of the prelude", fn() {
      // Arrange
      let unit =
        make_unit(version, "src/app/models/user", ["select null::result as a"])

      // Act
      let found = run_project([unit], types_file)

      // Assert
      found
      |> should
      |> be_equal(
        Error([
          Problem(
            "src/app/models/user/q1.sql",
            1,
            "the type result gives the Gleam type Result, which is a type or a constructor of the Gleam prelude or of gleam/option; rename the type",
          ),
        ]),
      )
      |> or_fail_with("Expected the refusal of Result")
    }),
    it("path_of gives the module in the folder of the model folder", fn() {
      // Act
      let unit =
        make_unit(version, "src/app/models/user", ["select null::mood as a"])
      let assert Ok(Some(file)) = run_project([unit], types_file)
      let found = file.path

      // Assert
      found
      |> should
      |> be_equal("src/app/models/database_types.gleam")
      |> or_fail_with("Expected src/app/models/database_types.gleam")
    }),
    it("header_line names the folder", fn() {
      // Act
      let unit =
        make_unit(version, "src/app/models/user", ["select null::mood as a"])
      let assert [found, ..] = split(get_text(unit), "\n")

      // Assert
      found
      |> should
      |> be_equal(
        "//// Generated by dream_model from the types of the database that the models in src/app/models use. Do not edit.",
      )
      |> or_fail_with("Expected the header line")
    }),
    it("the module of a composite type holds its fields", fn() {
      // Arrange
      let unit =
        make_unit(version, "src/app/models/user", ["select null::address as a"])

      // Act
      let found =
        contains(
          get_text(unit),
          "Address(street: Option(String), city: Option(String), zip: Option(String))",
        )

      // Assert
      found
      |> should
      |> be_equal(True)
      |> or_fail_with("Expected the three fields of address")
    }),
    it("keeps the path of the module", fn() {
      // Arrange
      let unit =
        make_unit(version, "src/app/models/user", ["select null::mood as a"])

      // Act
      let found = run_project([unit], types_file)

      // Assert
      found
      |> result.map(option.map(_, fn(module) { module.path }))
      |> should
      |> be_equal(Ok(Some("src/app/models/database_types.gleam")))
      |> or_fail_with("Expected the path of the module")
    }),
  ])
}

const types_file = "app/models/database_types.gleam"

fn make_unit(version: Int, folder: String, files: List(String)) -> Project {
  Project(version, drop_start(folder, 4), index_map(files, name_sql_file))
}

fn name_sql_file(sql: String, index: Int) {
  #("q" <> to_string(index + 1) <> ".sql", sql)
}

fn get_text(unit: Project) -> String {
  let assert Ok(text) = generate_file([unit], types_file)
  text
}

fn extract_type_name(line: String) -> String {
  let assert ["pub", "type", name, "{"] = split(line, " ")
  name
}

fn get_spot_hash(version: Int) -> String {
  let connection = connect(version, database())
  let assert Ok(hash) =
    load_schema_fingerprint([], ["public.spot_to_string"], connection)
  close(connection)
  hash
}

/// The codec function of each composite type of a module that has fields,
/// and the function that gives its fields.
fn codec_functions(text: String) -> List(String) {
  split(text, "\n\n")
  |> filter(fn(part) {
    has_codec_functions(part) || contains(part, "    field(")
  })
}

/// The text after the last empty line: the last function.
fn last_part(text: String) -> String {
  split(text, "\n\n")
  |> last
  |> unwrap(text)
}

/// The module of the enum spot_to_string, after `gleam format`.
const spot_module =
  "//// Generated by dream_model from the types of the database that the models in src use. Do not edit.

import dream_postgres/boot_check.{SchemaFingerprint}
import dream_postgres/codec.{type Codec, enum}

/// The tables and composite types that the types of this module come
/// from, the types that their queries use, and the fingerprint of their
/// schema when dream_model generated the module. Give it to
/// `boot_check.validate_schema` when the application starts, next to the
/// fingerprints of the model modules.
pub const schema_fingerprint =
  SchemaFingerprint(
    module: \"database_types\",
    tables: [],
    types: [\"public.spot_to_string\"],
    hash: \"EXPECTED_HASH\",
  )

/// The enum spot_to_string of the database.
pub type SpotToString {
  /// The PostgreSQL label \"there\".
  There
}

/// The codec of the enum spot_to_string. A query that uses it checks the labels against the database before it runs.
///
/// ```gleam
/// import database_types.{spot_to_string_codec}
///
/// pub fn example() {
///   spot_to_string_codec()
/// }
/// ```
pub fn spot_to_string_codec() -> Codec(SpotToString) {
  enum(\"spot_to_string\", #(There, \"there\"), [])
}
"

fn has_codec_functions(part: String) -> Bool {
  contains(part, "composite(\n") && contains(part, "use ")
}
