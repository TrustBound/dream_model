# Dependency Compatibility Analysis Report

This is the historical Rangefinder measurement. The release branch now pins Dream Postgres and Dream Quality to the commits in `gleam.toml`. Remeasure both against Hex before promotion to `main`.

Rangefinder ran `gleam build` with development dependencies. The search ran 20 builds, including the combined minimum. These results describe compilation only. The Postgres Git revision stayed fixed during the search.

**Project**: `.`
**Generated**: 2026-12-22
**Duration**: 1m 32s

## Summary

| Metric              | Value                         |
|---------------------|-------------------------------|
| Packages analyzed   | 10                            |
| Full range found    | 10                            |
| Partial range found | 0                             |
| No range found      | 0                             |
| Skipped             | 0                             |
| Versions available     | 232                           |
| Single dependency builds | 19 |
| Combined minimum builds | 1 |
| Resolution conflicts before compilation | 2 |

## Build configuration

**Build command**
  - `gleam build`

**Include dev dependencies**: Yes
**Excluded packages**: None
**Resolve only**: No

## The combined minimum build passed

All ten minimum versions compiled together.

**Resolved versions at minimums**:

| Package         | Version |
|-----------------|---------|
| dream_errors    | 2.0.0   |
| dream_quality   | 1.0.0   |
| dream_snippets  | 1.0.0   |
| dream_standards | 1.0.0   |
| dream_test      | 3.1.0   |
| filepath        | 1.1.0   |
| gleam_erlang    | 1.1.0   |
| gleam_stdlib    | 1.0.0   |
| simplifile      | 2.7.0   |
| tom             | 2.1.0   |

## Earlier versions

The search found no lower minimums.

## Recommended gleam.toml

Keep the runtime and development requirements in their respective sections of `gleam.toml`.

### Runtime dependencies <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/gleam.toml#L27-L34"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```toml
[dependencies]
gleam_stdlib = ">= 1.0.0 and < 2.0.0"
gleam_erlang = ">= 1.1.0 and < 2.0.0"
simplifile = ">= 2.7.0 and < 3.0.0"
filepath = ">= 1.1.0 and < 2.0.0"
tom = ">= 2.1.0 and < 3.0.0"
dream_postgres = { git = "https://github.com/TrustBound/dream_postgres.git", ref = "d8a24a7de43017d998363440a849c475e2869dd9" }
dream_errors = ">= 2.0.0 and < 3.0.0"
```

### Development dependencies <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/gleam.toml#L36-L40"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```toml
[dev-dependencies]
dream_quality = ">= 1.0.0 and < 2.0.0"
dream_standards = ">= 1.0.0 and < 2.0.0"
dream_test = ">= 3.1.0 and < 4.0.0"
dream_snippets = ">= 1.0.0 and < 2.0.0"
```

## Bottleneck Analysis

The [constraint matrix](CONSTRAINT_ANALYSIS.md) identifies the packages responsible for each lower bound.

- **dream_errors**: Minimum >= 2.0.0 (forced by: dream_quality)
- **filepath**: Minimum >= 1.0.0 (forced by: simplifile)
- **gleam_erlang**: Minimum >= 1.0.0 (forced by: dream_test)
- **gleam_stdlib**: Minimum >= 1.0.0 (forced by: dream_errors, dream_quality, dream_snippets, dream_standards)
- **simplifile**: Minimum >= 2.7.0 (forced by: dream_quality)
- **tom**: Minimum >= 2.1.0 (forced by: dream_quality)
- **dream_quality**: Minimum >= 1.0.0 (forced by: dream_standards)

## Individual dependency builds

The input column records the original requirement. Builds count the individual pins that reached the compiler, including failed builds. The minimum and maximum columns give the endpoints that compiled. Available versions include releases the search did not need to try.

| Package         | Input constraint   | Lowest | Highest | Available | Builds | Status |
|-----------------|----------------------|--------|---------|-----------|--------|--------|
| dream_errors | >= 2.0.0 and < 3.0.0 | 2.0.0 | 2.0.0 | 2 | 1 | ✅ |
| filepath | >= 1.1.0 and < 2.0.0 | 1.1.0 | 1.1.2 | 6 | 2 | ✅ |
| gleam_erlang | >= 1.0.0 and < 2.0.0 | 1.1.0 | 1.3.0 | 46 | 3 | ✅ |
| gleam_stdlib | >= 1.0.0 and < 2.0.0 | 1.0.0 | 1.3.2 | 106 | 3 | ✅ |
| simplifile | >= 2.3.0 and < 3.0.0 | 2.7.0 | 2.7.0 | 45 | 1 | ✅ |
| tom | >= 2.0.0 and < 3.0.0 | 2.1.0 | 2.1.0 | 12 | 1 | ✅ |
| dream_quality | 1.0.0 | 1.0.0 | 1.0.0 | 1 | 1 | ✅ |
| dream_snippets | >= 1.0.0 and < 2.0.0 | 1.0.0 | 1.0.0 | 1 | 1 | ✅ |
| dream_standards | 1.0.0 | 1.0.0 | 1.0.0 | 1 | 1 | ✅ |
| dream_test | >= 3.1.0 and < 4.0.0 | 3.1.0 | 3.1.0 | 12 | 5 | ✅ |

## Resolved Dependencies at Boundaries

The following lists give the direct Hex versions resolved at each endpoint.

### dream_errors

**At lowest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - filepath: 1.1.2
  - gleam_erlang: 1.3.0
  - gleam_stdlib: 1.3.2
  - simplifile: 2.7.0
  - tom: 2.1.0

**At highest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - filepath: 1.1.2
  - gleam_erlang: 1.3.0
  - gleam_stdlib: 1.3.2
  - simplifile: 2.7.0
  - tom: 2.1.0

### filepath

**At lowest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - filepath: 1.1.0
  - gleam_erlang: 1.3.0
  - gleam_stdlib: 1.3.2
  - simplifile: 2.7.0
  - tom: 2.1.0

**At highest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - filepath: 1.1.2
  - gleam_erlang: 1.3.0
  - gleam_stdlib: 1.3.2
  - simplifile: 2.7.0
  - tom: 2.1.0

### gleam_erlang

**At lowest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - filepath: 1.1.2
  - gleam_erlang: 1.1.0
  - gleam_stdlib: 1.3.2
  - simplifile: 2.7.0
  - tom: 2.1.0

**At highest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - filepath: 1.1.2
  - gleam_erlang: 1.3.0
  - gleam_stdlib: 1.3.2
  - simplifile: 2.7.0
  - tom: 2.1.0

### gleam_stdlib

**At lowest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - filepath: 1.1.2
  - gleam_erlang: 1.3.0
  - gleam_stdlib: 1.0.0
  - simplifile: 2.7.0
  - tom: 2.1.0

**At highest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - filepath: 1.1.2
  - gleam_erlang: 1.3.0
  - gleam_stdlib: 1.3.2
  - simplifile: 2.7.0
  - tom: 2.1.0

### simplifile

**At lowest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - filepath: 1.1.2
  - gleam_erlang: 1.3.0
  - gleam_stdlib: 1.3.2
  - simplifile: 2.7.0
  - tom: 2.1.0

**At highest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - filepath: 1.1.2
  - gleam_erlang: 1.3.0
  - gleam_stdlib: 1.3.2
  - simplifile: 2.7.0
  - tom: 2.1.0

### tom

**At lowest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - filepath: 1.1.2
  - gleam_erlang: 1.3.0
  - gleam_stdlib: 1.3.2
  - simplifile: 2.7.0
  - tom: 2.1.0

**At highest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - filepath: 1.1.2
  - gleam_erlang: 1.3.0
  - gleam_stdlib: 1.3.2
  - simplifile: 2.7.0
  - tom: 2.1.0

### dream_quality

**At lowest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - filepath: 1.1.2
  - gleam_erlang: 1.3.0
  - gleam_stdlib: 1.3.2
  - simplifile: 2.7.0
  - tom: 2.1.0

**At highest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - filepath: 1.1.2
  - gleam_erlang: 1.3.0
  - gleam_stdlib: 1.3.2
  - simplifile: 2.7.0
  - tom: 2.1.0

### dream_snippets

**At lowest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - filepath: 1.1.2
  - gleam_erlang: 1.3.0
  - gleam_stdlib: 1.3.2
  - simplifile: 2.7.0
  - tom: 2.1.0

**At highest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - filepath: 1.1.2
  - gleam_erlang: 1.3.0
  - gleam_stdlib: 1.3.2
  - simplifile: 2.7.0
  - tom: 2.1.0

### dream_standards

**At lowest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - filepath: 1.1.2
  - gleam_erlang: 1.3.0
  - gleam_stdlib: 1.3.2
  - simplifile: 2.7.0
  - tom: 2.1.0

**At highest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - filepath: 1.1.2
  - gleam_erlang: 1.3.0
  - gleam_stdlib: 1.3.2
  - simplifile: 2.7.0
  - tom: 2.1.0

### dream_test

**At lowest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - filepath: 1.1.2
  - gleam_erlang: 1.3.0
  - gleam_stdlib: 1.3.2
  - simplifile: 2.7.0
  - tom: 2.1.0

**At highest**:
  - dream_errors: 2.0.0
  - dream_quality: 1.0.0
  - dream_snippets: 1.0.0
  - dream_standards: 1.0.0
  - dream_test: 3.1.0
  - filepath: 1.1.2
  - gleam_erlang: 1.3.0
  - gleam_stdlib: 1.3.2
  - simplifile: 2.7.0
  - tom: 2.1.0

## Reproduction

Rangefinder used Gleam 1.19.2 with development dependencies included. Run `gleam run -m dream_rangefinder -- --project <checkout> --include-dev-deps --test-command "gleam build"` from the Rangefinder checkout. The measured local input was `2971c2f80bb40a97b7c77015040547016559ac18`. The versions available on Hex can change.

Check the combined minimums with a fresh build. An incremental compilation can reuse a module that disappeared when a dependency changed.
