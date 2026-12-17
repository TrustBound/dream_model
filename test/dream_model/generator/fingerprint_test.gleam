//// Tests for `dream_model/generator/fingerprint`: the boot check of
//// dream_postgres accepts the hash that the generator writes.

import dream_model/generator/fingerprint
import dream_model/nullability.{close, connect}
import dream_postgres/boot_check.{SchemaFingerprint, check_schema}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/model_database.{url}
import fixtures/servers

pub fn tests(version: Int) -> TestSuite {
  describe("dream_model/generator/fingerprint", [
    group("compute", [
      it("gives a hash that the boot check accepts for two tables", fn() {
        // Arrange
        let tables = ["public.posts", "public.users"]

        // Act
        let checked = check_at_boot(version, tables, [])

        // Assert
        checked
        |> should
        |> be_equal(Ok(Nil))
        |> or_fail_with("Expected the boot check to accept the hash")
      }),
      it("gives a hash that the boot check accepts for a quoted name", fn() {
        // Arrange
        let tables = ["public.\"Odd Names\"", "public.events"]

        // Act
        let checked = check_at_boot(version, tables, [])

        // Assert
        checked
        |> should
        |> be_equal(Ok(Nil))
        |> or_fail_with("Expected the boot check to accept the hash")
      }),
    ]),
    group("compute with types", [
      it(
        "gives a hash that the boot check accepts for enums, composites and ranges",
        fn() {
          // Arrange
          let tables = ["public.users"]
          let types = [
            "archive.mood", "public.\"9types\"", "public.float_range",
            "public.mood", "public.nested_place",
          ]

          // Act
          let checked = check_at_boot(version, tables, types)

          // Assert
          checked
          |> should
          |> be_equal(Ok(Nil))
          |> or_fail_with("Expected the boot check to accept the hash")
        },
      ),
      it("gives a hash that the boot check accepts for a missing type", fn() {
        // Arrange
        let types = ["public.no_such_type"]

        // Act
        let checked = check_at_boot(version, [], types)

        // Assert
        checked
        |> should
        |> be_equal(Ok(Nil))
        |> or_fail_with("Expected the boot check to accept the hash")
      }),
    ]),
  ])
}

/// Works out the hash as the generator does, then runs the boot check of
/// dream_postgres with it, as a generated module does.
fn check_at_boot(
  version: Int,
  tables: List(String),
  types: List(String),
) -> Result(Nil, Nil) {
  let assert Ok(analyzer) = connect(url(version))
  let found = fingerprint.compute(analyzer, tables, types)
  close(analyzer)
  case found {
    Error(_) -> Error(Nil)
    Ok(hash) -> check_hash(version, tables, types, hash)
  }
}

fn check_hash(
  version: Int,
  tables: List(String),
  types: List(String),
  hash: String,
) -> Result(Nil, Nil) {
  let connection = servers.connect(version, model_database.database())
  let checked =
    check_schema(connection, [
      SchemaFingerprint(module: "app/models/test", tables:, types:, hash:),
    ])
  servers.close(connection)
  case checked {
    Ok(Nil) -> Ok(Nil)
    Error(_) -> Error(Nil)
  }
}
