//// The fuzzer with fixed seeds, on each PostgreSQL version: random schemas,
//// data and queries, as in the proof of concept's `fuzz.py`. The long run
//// with a new seed is `gleam run -m fuzz` (see test/fuzz.gleam).

import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/types.{AfterAll, AfterEach, BeforeAll, BeforeEach, Group, Test}
import dream_test/unit.{type UnitNode, describe, it}
import fuzz/run.{Settings}
import gleam/int.{to_string}
import gleam/list.{map}
import gleam/option.{Some}

/// The seeds of the normal test run.
pub const seeds = [101, 202, 303]

/// The random schemas for each seed.
pub const schemas = 15

/// The random queries for each schema.
pub const queries = 40

/// The fuzz tests on one PostgreSQL version.
pub fn tests(version: Int) -> TestSuite {
  describe(
    "fuzzer on PostgreSQL " <> to_string(version),
    map(seeds, fn(seed) {
      without_short_timeout(
        it("seed " <> to_string(seed) <> " finds no wrong decision", fn() {
          // Arrange
          let settings = Settings(version:, seed:, schemas:, queries:)

          // Act
          let report = run.run(settings)

          // Assert
          report.failures
          |> should
          |> be_equal([])
          |> or_fail_with(
            "Expected no failures; replay with DREAM_MODEL_TEST_VERSIONS="
            <> to_string(version)
            <> " gleam run -m fuzz -- --seed "
            <> to_string(seed)
            <> " --schemas "
            <> to_string(schemas)
            <> " --queries "
            <> to_string(queries),
          )
        }),
      )
    }),
  )
}

/// A seed runs 600 queries against PostgreSQL, with work that does not
/// depend on time. On a busy machine it takes longer than the default
/// timeout of 2 minutes of a test, and a timeout then says nothing about
/// the decisions. So a seed gets the timeout of its whole group, 1 hour.
fn without_short_timeout(node: UnitNode) -> UnitNode {
  case node {
    Test(..) -> Test(..node, timeout_ms: Some(3_600_000))
    Group(..) | BeforeAll(..) | BeforeEach(..) | AfterEach(..) | AfterAll(..) ->
      node
  }
}
