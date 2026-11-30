//// Tests for `dream_model/generator/database_types`, with SQL files
//// analyzed on the generator database. The end-to-end tests compare the
//// whole formatted module of the app; these tests check the refusals, the
//// notes and single parts.

import dream_model/generator/database_types.{
  TypesModule, header_line, path_of, relations, render, used_types,
}
import dream_model/generator/gleam_type.{
  CompositeDefinition, EnumDefinition, GeneratedEnum, GeneratedRecord,
  StringType,
}
import dream_model/generator/model.{type Unit, Unit}
import dream_model/generator/query.{Model, Problem}
import dream_model/nullability
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/model_database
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
        GeneratedEnum(EnumDefinition("mood", "Mood", ["happy", "sad"])),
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
          "/// Decodes a column of the composite type nothing.\npub fn nothing_decoder() -> Decoder(Nothing) {\n  success(Nothing)\n}\n",
        )),
      )
      |> or_fail_with("Expected a decoder with no fields")
    }),
    it("writes the value function of each composite type", fn() {
      // Arrange
      let unit =
        make_unit(version, "src/app/models/user", [
          "select null::nested_place as here, null::nothing as nothing",
        ])

      // Act
      let found = render("src/app/models", [unit], "abc")

      // Assert
      found
      |> result.map(option.map(_, fn(module) { value_functions(module.text) }))
      |> should
      |> be_equal(
        Ok(
          option.Some([
            "/// Returns the parameter value of a value of Address: each field in the order of the composite type address, and NULL for a field that is `None`.\npub fn address(value: Address) -> Value {\n  composite([\n    nullable(text, value.street),\n    nullable(text, value.city),\n    nullable(text, value.zip),\n  ])\n}",
            "/// Returns the parameter value of a value of NestedPlace: each field in the order of the composite type nested_place, and NULL for a field that is `None`.\npub fn nested_place(value: NestedPlace) -> Value {\n  composite([\n    nullable(place, value.place),\n    nullable(array(nullable(place, _), _), value.places),\n  ])\n}",
            "/// Returns the parameter value of a value of Nothing: each field in the order of the composite type nothing, and NULL for a field that is `None`.\npub fn nothing(_value: Nothing) -> Value {\n  composite([])\n}",
            "/// Returns the parameter value of a value of Place: each field in the order of the composite type place, and NULL for a field that is `None`.\npub fn place(value: Place) -> Value {\n  composite([\n    nullable(text, value.name),\n    nullable(address, value.home),\n    nullable(mood, value.feeling),\n    nullable(array(nullable(text, _), _), value.tags),\n    nullable(point, value.spot),\n    nullable(numeric_text, value.amount),\n  ])\n}",
          ]),
        ),
      )
      |> or_fail_with("Expected client.composite of the fields in order")
    }),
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
    it("refuses a function name of an import", fn() {
      // Arrange
      let unit =
        make_unit(version, "src/app/models/user", ["select null::client as a"])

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
            "the type client gives the function client, which another type or an import of the module database_types also has; rename the type",
          ),
        ]),
      )
      |> or_fail_with("Expected the refusal of the function client")
    }),
    it("refuses a function name that two types give", fn() {
      // Arrange
      let unit =
        make_unit(version, "src/app/models/user", [
          "select null::spot as a",
          "select null::spot_to_string as b",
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
            "the type spot gives the function spot_to_string, which another type or an import of the module database_types also has; rename the type",
          ),
          Problem(
            "src/app/models/user/q2.sql",
            1,
            "the type spot_to_string gives the function spot_to_string, which another type or an import of the module database_types also has; rename the type",
          ),
        ]),
      )
      |> or_fail_with("Expected the refusal of both types")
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
        [#("street", StringType), #("city", StringType), #("zip", StringType)],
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

/// The text after the last empty line but one: the last function.
/// The value functions of the composite types of a module.
fn value_functions(text: String) -> List(String) {
  string.split(text, "\n\n")
  |> list.filter(fn(part) {
    string.starts_with(part, "/// Returns the parameter value of a value of ")
    && string.contains(part, "composite(")
  })
}

fn last_part(text: String) -> String {
  string.split(text, "\n\n/// ")
  |> list.last
  |> result.map(fn(part) { "/// " <> part })
  |> result.unwrap(text)
}

/// The module of the enum spot_to_string, before `gleam format`.
const spot_module =
  "//// Generated by dream_model from the types of the database that the models in src use. Do not edit.

import dream_postgres/client.{type Value, SchemaFingerprint, text}
import gleam/dynamic/decode.{type Decoder, failure, string, success, then}

/// The tables and composite types that the types of this module come
/// from, the types that their queries use, and the fingerprint of their
/// schema when dream_model generated the module. Give it to
/// `client.check_schema` when the application starts, next to the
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

/// Returns the label of a value of SpotToString.
pub fn spot_to_string_to_string(value: SpotToString) -> String {
  case value {
    There -> \"there\"
  }
}

/// Returns the value of SpotToString of a label, or `Error(Nil)` for a text that is not a label.
pub fn spot_to_string_from_string(label: String) -> Result(SpotToString, Nil) {
  case label {
    \"there\" -> Ok(There)
    _ -> Error(Nil)
  }
}

/// Returns the parameter value of a value of SpotToString.
pub fn spot_to_string(value: SpotToString) -> Value {
  text(spot_to_string_to_string(value))
}

/// Decodes a column of the enum spot_to_string. A label that the type does not know fails the decoder.
pub fn spot_to_string_decoder() -> Decoder(SpotToString) {
  use label <- then(string)
  case spot_to_string_from_string(label) {
    Ok(value) -> success(value)
    Error(Nil) -> failure(There, \"SpotToString\")
  }
}
"
