//// The end-to-end tests: the app in e2e/model_app, copied to
//// build/e2e/<version>/model_app, gets its models generated against PostgreSQL, the
//// modules are compared with the ones in e2e/model_app/src/app/models
//// (with the fingerprint hash left out, because it differs between
//// versions), and the app's test/model_app_test.gleam runs the generated
//// code against the database and prints one line per check, which must
//// equal e2e/model_app/expected_output.txt.
////
//// The copy needs the packages of the app in build/e2e/model_app/build:
//// `sh scripts/stand-ins.sh` puts them there until dream_postgres 3.0.0
//// and Dream 3.0.0 are on Hex. Each version has its own copy, so the
//// versions can run at the same time. A copy gets the build folder of
//// build/e2e/model_app once, and again when its packages.toml is not the
//// same. The tests of one version run one at a time.

import dream_model/command.{Outcome, run}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{before_all, describe, it}
import fixtures/model_database.{e2e_database, recreate}
import fixtures/servers
import gleam/int.{to_string}
import gleam/list.{drop, filter, flatten, reverse, take, try_each}
import gleam/result.{map_error, try}
import gleam/string.{concat, drop_start, split, split_once, starts_with}
import simplifile.{
  copy_directory, copy_file, create_directory_all, delete, describe_error,
  is_directory, write,
}

const source = "e2e/model_app"

/// The build folder with the packages of the app.
const packages_build = "build/e2e/model_app/build"

/// The copy of the app for a version.
fn copy_of(version: Int) -> String {
  "build/e2e/" <> to_string(version) <> "/model_app"
}

const url_variable = "MODEL_APP_DATABASE_URL"

/// The model `clash` holds names that are the same as names that a
/// generated module imports: the functions `parameter` and `returning`,
/// the parameter `int`, the type `Connection` and the fields `field` and
/// `success`. The generator keeps the module of each of these imports, and
/// the test that compiles the app proves that the module compiles.
const modules = ["clash", "database_types", "oddity", "post", "sample", "user"]

@external(erlang, "dream_model_test_ffi", "run")
fn run_program(
  program: String,
  arguments: List(String),
  directory: String,
  environment: List(#(String, String)),
) -> #(Int, String)

pub fn tests(version: Int) -> TestSuite {
  let copy = copy_of(version)
  let url = servers.url(version, e2e_database())
  let read_environment_variable = fn(name) {
    case name == url_variable {
      True -> Ok(url)
      False -> Error(Nil)
    }
  }
  describe(
    "the end-to-end app on PostgreSQL " <> to_string(version),
    flatten([
      [
        before_all(fn() { prepare(version, copy) }),
        it("--check lists every module as missing before generation", fn() {
          // Act
          let outcome = run(["--check"], copy, read_environment_variable)

          // Assert
          outcome
          |> should
          |> be_equal(Outcome(
            1,
            "missing src/app/models/clash.gleam\nmissing src/app/models/database_types.gleam\nmissing src/app/models/oddity.gleam\nmissing src/app/models/post.gleam\nmissing src/app/models/sample.gleam\nmissing src/app/models/user.gleam\nRun `gleam run -m dream_model` to write the modules again.\n",
          ))
          |> or_fail_with("Expected six missing modules")
        }),
        it(
          "writes the six modules, with a note on each prefixed constructor",
          fn() {
            // Act
            let outcome = run([], copy, read_environment_variable)

            // Assert
            outcome
            |> should
            |> be_equal(Outcome(
              0,
              "note: src/app/models/database_types.gleam: the label 'owner' of the enum invite_role is the constructor InviteRoleOwner, because Owner is the name of another constructor\nnote: src/app/models/database_types.gleam: the label 'owner' of the enum membership_role is the constructor MembershipRoleOwner, because Owner is the name of another constructor\nnote: src/app/models/database_types.gleam: the label 'Ok' of the enum odd_label is the constructor OddLabelOk, because Ok is the name of another constructor\nwrote src/app/models/clash.gleam\nwrote src/app/models/database_types.gleam\nwrote src/app/models/oddity.gleam\nwrote src/app/models/post.gleam\nwrote src/app/models/sample.gleam\nwrote src/app/models/user.gleam\n",
            ))
            |> or_fail_with("Expected six written modules and the notes")
          },
        ),
      ],
      list.map(modules, fn(module) {
        it("writes " <> module <> ".gleam as checked in", fn() {
          // Arrange
          let path = "/src/app/models/" <> module <> ".gleam"
          let assert Ok(expected) = simplifile.read(source <> path)

          // Act
          let written = simplifile.read(copy <> path)

          // Assert
          written
          |> result.map(without_hash)
          |> should
          |> be_equal(Ok(without_hash(expected)))
          |> or_fail_with("Expected the checked-in " <> module <> ".gleam")
        })
      }),
      [
        it("--check passes after the generation", fn() {
          // Act
          let outcome = run(["--check"], copy, read_environment_variable)

          // Assert
          outcome
          |> should
          |> be_equal(Outcome(
            0,
            "note: src/app/models/database_types.gleam: the label 'owner' of the enum invite_role is the constructor InviteRoleOwner, because Owner is the name of another constructor\nnote: src/app/models/database_types.gleam: the label 'owner' of the enum membership_role is the constructor MembershipRoleOwner, because Owner is the name of another constructor\nnote: src/app/models/database_types.gleam: the label 'Ok' of the enum odd_label is the constructor OddLabelOk, because Ok is the name of another constructor\nevery model module matches its .sql files (6 modules)\n",
          ))
          |> or_fail_with("Expected every module to match")
        }),
        it("--check lists a changed module", fn() {
          // Arrange
          let path = copy <> "/src/app/models/post.gleam"
          let assert Ok(text) = simplifile.read(path)
          let assert Ok(Nil) = write(path, text <> "\n// edited\n")

          // Act
          let outcome = run(["--check"], copy, read_environment_variable)
          let assert Ok(Nil) = write(path, text)

          // Assert
          outcome
          |> should
          |> be_equal(Outcome(
            1,
            "differs src/app/models/post.gleam\nRun `gleam run -m dream_model` to write the modules again.\n",
          ))
          |> or_fail_with("Expected the changed module")
        }),
        it("the command line says that the modules are unchanged", fn() {
          // Act
          let #(status, output) =
            run_program("sh", ["scripts/generate-models.sh"], copy, [
              #(url_variable, url),
            ])

          // Assert
          #(status, last_lines(output, 6))
          |> should
          |> be_equal(#(
            0,
            "unchanged src/app/models/clash.gleam\nunchanged src/app/models/database_types.gleam\nunchanged src/app/models/oddity.gleam\nunchanged src/app/models/post.gleam\nunchanged src/app/models/sample.gleam\nunchanged src/app/models/user.gleam\n",
          ))
          |> or_fail_with(output)
        }),
        it("the command line --check exits 0 when the modules match", fn() {
          // Act
          let #(status, output) =
            run_program("sh", ["scripts/check-models.sh"], copy, [
              #(url_variable, url),
            ])

          // Assert
          #(status, last_lines(output, 1))
          |> should
          |> be_equal(#(
            0,
            "every model module matches its .sql files (6 modules)\n",
          ))
          |> or_fail_with(output)
        }),
        it("the command line --check exits 1 for a missing module", fn() {
          // Arrange
          let path = copy <> "/src/app/models/sample.gleam"
          let assert Ok(text) = simplifile.read(path)
          let assert Ok(Nil) = delete(path)

          // Act
          let #(status, output) =
            run_program("sh", ["scripts/check-models.sh"], copy, [
              #(url_variable, url),
            ])
          let assert Ok(Nil) = write(path, text)

          // Assert
          #(status, last_lines(output, 2))
          |> should
          |> be_equal(#(
            1,
            "missing src/app/models/sample.gleam\nRun `gleam run -m dream_model` to write the modules again.\n",
          ))
          |> or_fail_with(output)
        }),
        it("compiles the modules and runs them against the database", fn() {
          // Arrange
          let assert Ok(expected) =
            simplifile.read(source <> "/expected_output.txt")

          // Act
          let #(status, output) =
            run_program("gleam", ["test"], copy, [#(url_variable, url)])

          // Assert
          #(status, transcript(output))
          |> should
          |> be_equal(#(0, expected))
          |> or_fail_with(output)
        }),
      ],
    ]),
  )
}

/// Makes a new database and a new copy of the app with no generated
/// modules, and keeps the packages of the copy.
fn prepare(version: Int, copy: String) -> Result(Nil, String) {
  use schema <- try(read(source <> "/schema.sql"))
  use Nil <- try(recreate(version, e2e_database(), schema))
  use Nil <- try(require_packages(copy))
  use Nil <- try(
    ["src", "test", "scripts", "gleam.toml", "manifest.toml"]
    |> try_each(fn(entry) {
      let _ = delete(copy <> "/" <> entry)
      copy_entry(copy, entry)
    }),
  )
  use Nil <- try(copy_dream_model(copy))
  try_each(modules, fn(module) {
    delete(copy <> "/src/app/models/" <> module <> ".gleam")
    |> map_error(describe_error)
  })
}

/// Copies the code under test into the packages of the app, and removes
/// its compiled copy, so `gleam run -m dream_model` in the app runs it.
fn copy_dream_model(copy: String) -> Result(Nil, String) {
  let package = copy <> "/build/packages/dream_model"
  let _ = delete(package <> "/src")
  let _ = delete(copy <> "/build/dev/erlang/dream_model")
  copy_directory(at: "src", to: package <> "/src")
  |> try(fn(_) { copy_file(at: "gleam.toml", to: package <> "/gleam.toml") })
  |> map_error(describe_error)
}

/// Checks that the app has its packages, and copies the build folder with
/// them into the copy of a version when the copy does not have the same
/// packages.toml.
fn require_packages(copy: String) -> Result(Nil, String) {
  let list_file = "/packages/packages.toml"
  case simplifile.read(packages_build <> list_file) {
    Ok(packages) ->
      case simplifile.read(copy <> "/build" <> list_file) {
        Ok(copied) if copied == packages -> Ok(Nil)
        _ -> {
          let _ = delete(copy <> "/build")
          let _ = create_directory_all(copy)
          copy_directory(at: packages_build, to: copy <> "/build")
          |> map_error(describe_error)
        }
      }
    Error(_) ->
      Error(
        "the end-to-end app has no packages; run `sh scripts/stand-ins.sh` first",
      )
  }
}

fn copy_entry(copy: String, entry: String) -> Result(Nil, String) {
  let from = source <> "/" <> entry
  let to = copy <> "/" <> entry
  case is_directory(from) {
    Ok(True) -> copy_directory(at: from, to:)
    _ -> copy_file(at: from, to:)
  }
  |> map_error(describe_error)
}

fn read(path: String) -> Result(String, String) {
  simplifile.read(path) |> map_error(describe_error)
}

/// The text without the value of the fingerprint hash.
fn without_hash(text: String) -> String {
  case split_once(text, "hash: \"") {
    Ok(#(before, after)) -> before <> "hash: \"" <> drop_start(after, 64)
    Error(Nil) -> text
  }
}

/// The last `count` lines of an output that ends with a line break.
fn last_lines(output: String, count: Int) -> String {
  split(output, "\n")
  |> reverse
  |> drop(1)
  |> take(count)
  |> reverse
  |> list.map(fn(line) { line <> "\n" })
  |> concat
}

/// The lines of the app's checks: the lines that start with `| `.
fn transcript(output: String) -> String {
  split(output, "\n")
  |> filter(starts_with(_, "| "))
  |> list.map(fn(line) { line <> "\n" })
  |> concat
}
