//// The test run. The database tests need the PostgreSQL servers of
//// docker-compose.yml (`make db-up`). Before the tests, this checks that
//// each server answers and creates the attack database and the generator
//// databases on each version that `DREAM_MODEL_TEST_VERSIONS` picks; the
//// run stops with one message when that fails.
////
//// The tests are in groups: one group of the tests that are the same on
//// every version, and one group for each version. Each version has its own
//// server and databases, so the groups run at the same time, each in its
//// own run. The suites of one group run one after the other. The line
//// coverage is measured over all the groups together.
////
//// Environment variables:
////
//// - `DREAM_MODEL_TEST_VERSIONS`: the versions, for example "16 18".
//// - `DREAM_MODEL_TEST_DATABASE_PREFIX`: a prefix for the name of each
////   database that the tests create (see `fixtures/servers`).
//// - `DREAM_MODEL_TEST_MODULES`: only the suites of these test modules, for
////   example "attack_test rules_test". The mutation test uses it. The run
////   then measures no coverage.
//// - `DREAM_MODEL_TEST_COVERAGE=off`: measure no coverage.
////
//// With arguments after `--`, for example `gleam test -- --only ...`, the
//// groups run one after the other in one run, so that `--only` sees every
//// test.
////
//// Each group writes "Finished: <group>, <n> tests, <n> failed, failed
//// modules: [<modules>]" at its end. The mutation test reads that line.

import dream_model/command_test.{unit_tests}
import dream_model/corpus_test
import dream_model/decision_test
import dream_model/docs_test
import dream_model/e2e_test
import dream_model/explanation_test.{example_tests}
import dream_model/fuzz_test
import dream_model/generator/database_types_test
import dream_model/generator/fingerprint_test
import dream_model/generator/gleam_type_test
import dream_model/generator/model_test
import dream_model/generator/name_test
import dream_model/generator/query_hint_test
import dream_model/generator/query_test
import dream_model/generator/unqualified_test
import dream_model/nullability/attack_test
import dream_model/nullability/hint_test
import dream_model/nullability/rules_test
import dream_model/postgres/catalog_test
import dream_model/postgres/hostile_names_test
import dream_model/postgres/node_dump_test
import dream_model/postgres/node_test
import dream_model/postgres/parameter_column_test
import dream_model/postgres/rejoin_test
import dream_model/postgres/tree_test
import dream_test/coverage.{
  type CoverageConfig, json_path, minimum_percent, show_missing,
}
import dream_test/matchers.{fail_with, succeed}
import dream_test/parallel.{ParallelConfig}
import dream_test/reporters/bdd
import dream_test/reporters/progress
import dream_test/runner.{
  type RunBuilder, add_suites, add_suites_with_config, default_timeout_ms,
  exit_on_failure, max_concurrency, progress_reporter, results_reporters, run,
  with_arguments,
}
import dream_test/suite.{type TestSuite}
import dream_test/types.{failed, is_failure, report_tests}
import dream_test/unit.{describe, it}
import fixtures/attack_database
import fixtures/model_database
import fixtures/servers.{check_reachable, default_versions}
import gleam/int.{to_string}
import gleam/io.{println, println_error}
import gleam/list.{
  any, append, contains, filter, filter_map, first, flat_map, fold, length, map,
  try_each, unique,
}
import gleam/result
import gleam/string.{join, split}

/// A suite of a test module: the same on every version, or one for each
/// version.
type Entry {
  Unit(module: String, suite: fn(Int) -> TestSuite)
  PerVersion(module: String, suite: fn(Int) -> TestSuite)
  EndToEnd(module: String, suite: fn(Int) -> TestSuite)
}

/// The suites of a group, each with the name of its test module, and the
/// suites of the group that run one test at a time.
type Group {
  Group(
    name: String,
    suites: List(#(String, TestSuite)),
    one_at_a_time: List(#(String, TestSuite)),
  )
}

pub fn main() -> Nil {
  let versions = servers.versions()
  let selected = select(entries())
  let groups = make_groups(selected, versions)
  let needs_databases = any(selected, fn(entry) { is_versioned(entry) })
  let prepared = {
    use Nil <- result.try(try_each([15, ..versions], check_reachable))
    prepare_databases(needs_databases, versions)
  }
  case prepared {
    Ok(Nil) ->
      run_groups(
        groups,
        versions,
        read_environment_variable("DREAM_MODEL_TEST_MODULES") != Error(Nil),
      )
    Error(message) -> {
      println_error(message)
      halt(1)
    }
  }
}

@external(erlang, "erlang", "halt")
fn halt(status: Int) -> Nil

@external(erlang, "dream_model_test_ffi", "read_environment_variable")
fn read_environment_variable(name: String) -> Result(String, Nil)

@external(erlang, "dream_model_test_ffi", "get_arguments")
fn get_arguments() -> List(String)

/// Each suite, in the order of the run. A `Unit` suite gets the first
/// version: some of them connect to its server.
fn entries() -> List(Entry) {
  [
    Unit("node_test", node_test.tests),
    Unit("node_dump_test", node_dump_test.tests),
    PerVersion("hint_test", hint_test.tests),
    PerVersion("query_hint_test", query_hint_test.tests),
    PerVersion("name_test", name_test.tests),
    PerVersion("unqualified_test", unqualified_test.tests),
    Unit("decision_test", fn(_) { decision_test.tests() }),
    Unit("command_test", fn(_) { unit_tests() }),
    Unit("tree_test", tree_test.tests),
    PerVersion("explanation_test", explanation_test.tests),
    PerVersion("editor_examples", example_tests),
    PerVersion("catalog_test", catalog_test.tests),
    PerVersion("rules_test", rules_test.tests),
    PerVersion("attack_test", attack_test.tests),
    PerVersion("rejoin_test", rejoin_test.tests),
    PerVersion("hostile_names_test", hostile_names_test.tests),
    PerVersion("gleam_type_test", gleam_type_test.tests),
    PerVersion("database_types_test", database_types_test.tests),
    PerVersion("parameter_column_test", parameter_column_test.tests),
    PerVersion("query_test", query_test.tests),
    PerVersion("fingerprint_test", fingerprint_test.tests),
    PerVersion("model_test", model_test.tests),
    PerVersion("command_test", command_test.tests),
    PerVersion("docs_test", docs_test.tests),
    PerVersion("fuzz_test", fuzz_test.tests),
    PerVersion("corpus_test", corpus_test.tests),
    EndToEnd("e2e_test", e2e_test.tests),
  ]
}

/// The entries of the modules of `DREAM_MODEL_TEST_MODULES`, or every entry.
/// Stops the run when a name is not the name of a test module.
fn select(all: List(Entry)) -> List(Entry) {
  select_requested(all)
}

fn make_groups(selected: List(Entry), versions: List(Int)) -> List(Group) {
  let first_version = first(versions) |> result.unwrap(16)
  let unit_suites =
    filter_map(selected, fn(entry) { create_groups(entry, first_version) })
  let version_groups =
    map(versions, fn(version) {
      let suites =
        filter_map(selected, fn(entry) { get_version_groups(entry, version) })
      // The end-to-end tests of one version share a copy of the app, so
      // they run one at a time.
      let one_at_a_time =
        filter_map(selected, fn(entry) { get_serial_groups(entry, version) })
      Group("PostgreSQL " <> to_string(version), suites, one_at_a_time)
    })
  [Group("the tests of every version", unit_suites, []), ..version_groups]
  |> filter(fn(group) { group.suites != [] || group.one_at_a_time != [] })
}

fn suites_of(pairs: List(#(String, TestSuite))) -> List(TestSuite) {
  map(pairs, fn(pair) { pair.1 })
}

/// Adds the suites of a group to a run, with the settings of the run.
fn add_group(builder: RunBuilder, group: Group) -> RunBuilder {
  builder
  |> add_suites(suites_of(group.suites))
  |> add_suites_with_config(
    ParallelConfig(max_concurrency: 1, default_timeout_ms: 300_000),
    suites_of(group.one_at_a_time),
  )
}

/// Runs the groups. Without arguments after `--`, each group runs in a run
/// of its own, and the runs go at the same time. With arguments, the
/// groups run one after the other in one run.
fn run_groups(groups: List(Group), versions: List(Int), filtered: Bool) -> Nil {
  let coverage_off = has_selected_tests(filtered)
  let builder = run_selected_groups(groups)
  let builder = case coverage_off {
    True -> builder
    False -> runner.coverage(builder, coverage_config(versions))
  }
  builder
  |> exit_on_failure()
  |> run()
  Nil
}

/// A test that runs the suites of a group in a run of its own, and fails
/// when a test of the group fails. The run of the group writes its own
/// report. The last line names the test modules with a failed test.
fn group_test(group: Group) {
  it(group.name, fn() {
    // Arrange
    println("Started: " <> group.name)
    let report =
      add_group(runner.new([]), group)
      |> default_timeout_ms(120_000)
      |> results_reporters([bdd.new()])
      |> with_arguments([])
      |> run()
    let failures =
      report_tests(report)
      |> filter(fn(result) { is_failure(result.status) })
    let modules =
      flat_map(failures, fn(result) {
        let suite_name = first(result.groups) |> result.unwrap("")
        append(group.suites, group.one_at_a_time)
        |> filter(fn(pair) { suite.name(pair.1) == suite_name })
        |> map(fn(pair) { pair.0 })
      })
      |> unique
    let count = to_string(length(failures))
    println(
      "Finished: "
      <> group.name
      <> ", "
      <> to_string(length(report_tests(report)))
      <> " tests, "
      <> count
      <> " failed, failed modules: ["
      <> join(modules, " ")
      <> "]",
    )

    // Act
    let actual_value = failed(report)

    // Assert
    case actual_value {
      False -> Ok(succeed())
      True ->
        Ok(fail_with(
          group.name
          <> ": "
          <> count
          <> " failed; the report of the group is above",
        ))
    }
  })
}

fn coverage_config(versions: List(Int)) -> CoverageConfig {
  let config =
    coverage.new()
    |> show_missing()
    |> json_path("build/coverage/coverage.json")
  case versions == default_versions {
    True -> minimum_percent(config, 100.0)
    False -> config
  }
}

fn is_versioned(entry: Entry) -> Bool {
  case entry {
    Unit(..) -> False
    PerVersion(..) | EndToEnd(..) -> True
  }
}

fn select_requested(all: List(Entry)) -> List(Entry) {
  case read_environment_variable("DREAM_MODEL_TEST_MODULES") {
    Error(Nil) -> all
    Ok(text) -> {
      let names =
        split(text, " ")
        |> filter(fn(name) { name != "" })
      let known = map(all, fn(entry) { entry.module })
      validate_selection(names, known, all)
    }
  }
}

fn validate_selection(
  names: List(String),
  known: List(String),
  all: List(Entry),
) -> List(Entry) {
  case filter(names, fn(name) { !contains(known, name) }) {
    [] -> filter(all, fn(entry) { contains(names, entry.module) })
    unknown -> {
      println_error(
        "DREAM_MODEL_TEST_MODULES names no test module: " <> join(unknown, " "),
      )
      halt(1)
      []
    }
  }
}

fn create_groups(
  entry: Entry,
  first_version: Int,
) -> Result(#(String, TestSuite), Nil) {
  case entry {
    Unit(module:, suite:) -> Ok(#(module, suite(first_version)))
    _ -> Error(Nil)
  }
}

fn has_selected_tests(filtered: Bool) -> Bool {
  filtered
  || read_environment_variable("DREAM_MODEL_TEST_COVERAGE") == Ok("off")
}

fn prepare_versions(versions: List(Int)) -> Result(Nil, String) {
  use Nil <- result.try(try_each(versions, attack_database.create))
  try_each(versions, model_database.create)
}

fn get_version_groups(
  entry: Entry,
  version: Int,
) -> Result(#(String, TestSuite), Nil) {
  case entry {
    PerVersion(module:, suite:) -> Ok(#(module, suite(version)))
    _ -> Error(Nil)
  }
}

fn run_selected_groups(groups: List(Group)) -> RunBuilder {
  case get_arguments() {
    [_, ..] ->
      fold(groups, runner.new([]), add_group)
      |> default_timeout_ms(120_000)
      |> progress_reporter(progress.new())
      |> results_reporters([bdd.new()])
    [] ->
      runner.new([describe("the test groups", map(groups, group_test))])
      |> max_concurrency(length(groups))
      |> default_timeout_ms(3_600_000)
  }
}

fn prepare_databases(needs_databases: Bool, versions: List(Int)) {
  case needs_databases {
    True -> prepare_versions(versions)
    False -> Ok(Nil)
  }
}

fn get_serial_groups(entry: Entry, version: Int) {
  case entry {
    EndToEnd(module:, suite:) -> Ok(#(module, suite(version)))
    _ -> Error(Nil)
  }
}
