//// Tests for `dream_model/generator/database_types`, with SQL files
//// analyzed on the generator database. The end-to-end tests compare the
//// whole formatted module of the app; these tests check the refusals, the
//// notes and single parts.

import dream_model/generator/database_types.{
  TypesModule, header_line, path_of, relations, render, used_types,
}
import dream_model/generator/gleam_type.{
  CompositeDefinition, EnumDefinition, GeneratedEnum, GeneratedRecord,
}
import dream_model/generator/model.{type Unit, Unit}
import dream_model/generator/query.{Model, Problem}
import dream_model/nullability
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/model_database
import fixtures/standard_types.{text_type}
import gleam/int
import gleam/list
import gleam/option.{None}
import gleam/result
import gleam/string

pub fn tests(version: Int) -> TestSuite {
  describe("dream_model/generator/database_types", [
    it("renders nothing for models that use no enum or composite type", fn() {
      // Arrange
      let unit =
        make_unit(version, "src/app/models/user", ["select id from users"])

      // Act
      let found = render("src/app/models", [unit], "abc")

      // Assert
      found
      |> should
      |> be_equal(Ok(None))
      |> or_fail_with("Expected no module")
    }),
    it("used_types lists each type one time, sorted by the Gleam name", fn() {
      // Arrange
      let unit =
        make_unit(version, "src/app/models/user", [
          "select null::place as place",
          "select null::mood as feeling",
        ])

      // Act
      let found = used_types([unit]) |> list.map(type_name)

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
      let found = used_types([unit])

      // Assert
      found
      |> should
      |> be_equal([
        GeneratedEnum(EnumDefinition("mood", "mood", "Mood", ["happy", "sad"])),
      ])
      |> or_fail_with("Expected the enum of the parameter")
    }),
    it(
      "relations lists the tables that use a type and each composite type",
      fn() {
        // Arrange
        let unit =
          make_unit(version, "src/app/models/user", [
            "select feeling from samples",
            "select id from users",
            "select null::address as home",
          ])

        // Act
        let found = relations([unit])

        // Assert
        found
        |> should
        |> be_equal(["public.address", "public.samples"])
        |> or_fail_with("Expected the composite type and the table of samples")
      },
    ),
    it("writes the module of one enum in the folder src", fn() {
      // Arrange
      let unit =
        make_unit(version, "src/models", ["select null::spot_to_string as spot"])

      // Act
      let found = render("src", [unit], "abc")

      // Assert
      found
      |> result.map(option.map(_, fn(module) { module.text }))
      |> should
      |> be_equal(Ok(option.Some(spot_module)))
      |> or_fail_with("Expected the module of spot_to_string")
    }),
    it("writes a composite type with no fields", fn() {
      // Arrange
      let unit =
        make_unit(version, "src/app/models/user", [
          "select null::nothing as nothing",
        ])

      // Act
      let found = render("src/app/models", [unit], "abc")

      // Assert
      found
      |> result.map(option.map(_, fn(module) { last_part(module.text) }))
      |> should
      |> be_equal(
        Ok(option.Some(
          "fn nothing_fields(_value: Nothing) -> List(Field) {\n  []\n}\n",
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
        let found = render("src/app/models", [unit], "abc")

        // Assert
        found
        |> result.map(
          option.map(_, fn(module) { codec_functions(module.text) }),
        )
        |> should
        |> be_equal(
          Ok(
            option.Some([
              "/// The codec of the composite type address. It reads and writes the fields in the order of the type.\npub fn address_codec() -> Codec(Address) {\n  composite(\n    \"address\",\n    read: {\n      use street <- column(nullable(text))\n      use city <- column(nullable(text))\n      use zip <- column(nullable(text))\n      row(Address(street:, city:, zip:))\n    },\n    write: address_fields,\n    placeholder: Address(street: None, city: None, zip: None),\n  )\n}",
              "fn address_fields(value: Address) -> List(Field) {\n  [\n    field(nullable(text), value.street),\n    field(nullable(text), value.city),\n    field(nullable(text), value.zip),\n  ]\n}",
              "/// The codec of the composite type nested_place. It reads and writes the fields in the order of the type.\npub fn nested_place_codec() -> Codec(NestedPlace) {\n  composite(\n    \"nested_place\",\n    read: {\n      use place <- column(nullable(place_codec()))\n      use places <- column(nullable(array(nullable(place_codec()))))\n      row(NestedPlace(place:, places:))\n    },\n    write: nested_place_fields,\n    placeholder: NestedPlace(place: None, places: None),\n  )\n}",
              "fn nested_place_fields(value: NestedPlace) -> List(Field) {\n  [\n    field(nullable(place_codec()), value.place),\n    field(nullable(array(nullable(place_codec()))), value.places),\n  ]\n}",
              "/// The codec of the composite type place. It reads and writes the fields in the order of the type.\npub fn place_codec() -> Codec(Place) {\n  composite(\n    \"place\",\n    read: {\n      use name <- column(nullable(text))\n      use home <- column(nullable(address_codec()))\n      use feeling <- column(nullable(mood_codec()))\n      use tags <- column(nullable(array(nullable(text))))\n      use spot <- column(nullable(point))\n      use amount <- column(nullable(numeric))\n      row(Place(name:, home:, feeling:, tags:, spot:, amount:))\n    },\n    write: place_fields,\n    placeholder: Place(name: None, home: None, feeling: None, tags: None, spot: None, amount: None),\n  )\n}",
              "fn place_fields(value: Place) -> List(Field) {\n  [\n    field(nullable(text), value.name),\n    field(nullable(address_codec()), value.home),\n    field(nullable(mood_codec()), value.feeling),\n    field(nullable(array(nullable(text))), value.tags),\n    field(nullable(point), value.spot),\n    field(nullable(numeric), value.amount),\n  ]\n}\n",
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
      let found = render("src/app/models", [unit], "abc")

      // Assert
      found
      |> result.map(option.map(_, fn(module) { module.notes }))
      |> should
      |> be_equal(
        Ok(
          option.Some([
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
      let found = render("src/app/models", [unit], "abc")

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
      let found = render("src/app/models", [unit], "abc")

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
      let found = path_of("src/app/models/user")

      // Assert
      found
      |> should
      |> be_equal("src/app/models/database_types.gleam")
      |> or_fail_with("Expected src/app/models/database_types.gleam")
    }),
    it("header_line names the folder", fn() {
      // Act
      let found = header_line("src/app/models")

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
        used_types([unit])
        |> list.map(fn(found) {
          case found {
            GeneratedRecord(CompositeDefinition(fields:, ..)) -> fields
            _ -> []
          }
        })

      // Assert
      found
      |> should
      |> be_equal([
        [#("street", text_type), #("city", text_type), #("zip", text_type)],
      ])
      |> or_fail_with("Expected the three fields of address")
    }),
    it("keeps the path of the module", fn() {
      // Arrange
      let unit =
        make_unit(version, "src/app/models/user", ["select null::mood as a"])

      // Act
      let found = render("src/app/models", [unit], "abc")

      // Assert
      found
      |> result.map(
        option.map(_, fn(module) {
          let TypesModule(path:, ..) = module
          path
        }),
      )
      |> should
      |> be_equal(Ok(option.Some("src/app/models/database_types.gleam")))
      |> or_fail_with("Expected the path of the module")
    }),
  ])
}

/// Analyzes SQL files of one model folder, named q1.sql, q2.sql, and so on.
fn make_unit(version: Int, folder: String, files: List(String)) -> Unit {
  let assert Ok(analyzer) = nullability.connect(model_database.url(version))
  let model_info =
    Model(module: string.drop_start(folder, 4), type_name: "User")
  let #(queries, analyzer, _) =
    list.fold(files, #([], analyzer, 1), fn(state, sql) {
      let #(queries, analyzer, index) = state
      let file = folder <> "/q" <> int.to_string(index) <> ".sql"
      let #(found, analyzer) = query.analyze(analyzer, model_info, file, sql)
      let assert Ok(found) = found
      #([found, ..queries], analyzer, index + 1)
    })
  let _ = nullability.close(analyzer)
  Unit(model: model_info, folder:, queries: list.reverse(queries))
}

fn type_name(found: gleam_type.Generated) -> String {
  case found {
    GeneratedEnum(definition) -> definition.type_name
    GeneratedRecord(definition) -> definition.type_name
  }
}

/// The codec function of each composite type of a module that has fields,
/// and the function that gives its fields.
fn codec_functions(text: String) -> List(String) {
  string.split(text, "\n\n")
  |> list.filter(fn(part) {
    string.contains(part, "composite(\n")
    && string.contains(part, "use ")
    || string.contains(part, "    field(")
  })
}

/// The text after the last empty line: the last function.
fn last_part(text: String) -> String {
  string.split(text, "\n\n")
  |> list.last
  |> result.unwrap(text)
}

/// The module of the enum spot_to_string, before `gleam format`.
const spot_module =
  "//// Generated by dream_model from the types of the database that the models in src use. Do not edit.

import dream_postgres/boot_check.{SchemaFingerprint}
import dream_postgres/codec.{type Codec, enum}

/// The tables and composite types that the types of this module come
/// from, the types that their queries use, and the fingerprint of their
/// schema when dream_model generated the module. Give it to
/// `boot_check.check_schema` when the application starts, next to the
/// fingerprints of the model modules.
pub const schema_fingerprint = SchemaFingerprint(
  module: \"database_types\",
  tables: [],
  types: [\"public.spot_to_string\"],
  hash: \"abc\",
)

/// The enum spot_to_string of the database.
pub type SpotToString {
  There
}

/// The codec of the enum spot_to_string. A query that uses it checks the labels against the database before it runs.
pub fn spot_to_string_codec() -> Codec(SpotToString) {
  enum(\"spot_to_string\", #(There, \"there\"), [])
}
"
