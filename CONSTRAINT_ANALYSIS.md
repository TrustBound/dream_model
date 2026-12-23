# Constraint Matrix Analysis

## What Each Package Requires

This table shows the version constraints each package places on shared dependencies.

| Package (version)             | dream_errors | filepath | gleam_erlang | gleam_stdlib | simplifile | tom      | dream_quality | dream_snippets | dream_standards | dream_test |
|-------------------------------|--------------|----------|--------------|--------------|------------|----------|---------------|----------------|-----------------|------------|
| dream_errors (2.0.0)          | -            | -        | -            | >= 1.0.0     | -          | -        | -             | -              | -               | -          |
| filepath (1.1.2)              | -            | -        | -            | >= 0.43.0    | -          | -        | -             | -              | -               | -          |
| gleam_erlang (1.3.0)          | -            | -        | -            | >= 0.53.0    | -          | -        | -             | -              | -               | -          |
| gleam_stdlib (1.0.5)          | -            | -        | -            | -            | -          | -        | -             | -              | -               | -          |
| simplifile (2.7.0)            | -            | >= 1.0.0 | -            | >= 0.34.0    | -          | -        | -             | -              | -               | -          |
| tom (2.1.0)                   | -            | -        | -            | >= 0.53.0    | -          | -        | -             | -              | -               | -          |
| dream_quality (1.0.0) [dev]   | >= 2.0.0     | -        | -            | >= 1.0.0     | >= 2.7.0   | >= 2.1.0 | -             | -              | -               | -          |
| dream_snippets (1.0.0) [dev]  | -            | -        | -            | >= 1.0.0     | >= 2.4.0   | >= 2.0.2 | -             | -              | -               | -          |
| dream_standards (1.0.0) [dev] | -            | -        | -            | >= 1.0.0     | -          | -        | >= 1.0.0      | -              | -               | -          |
| dream_test (3.1.0) [dev]      | -            | -        | >= 1.0.0     | >= 0.60.0    | -          | -        | -             | -              | -               | -          |

## Bottleneck Analysis

Rangefinder identified the following lower bounds in the dependency versions shown above.

- **dream_errors**: Minimum >= 2.0.0 (forced by: dream_quality)
- **filepath**: Minimum >= 1.0.0 (forced by: simplifile)
- **gleam_erlang**: Minimum >= 1.0.0 (forced by: dream_test)
- **gleam_stdlib**: Minimum >= 1.0.0 (forced by: dream_errors, dream_quality, dream_snippets, dream_standards)
- **simplifile**: Minimum >= 2.7.0 (forced by: dream_quality)
- **tom**: Minimum >= 2.1.0 (forced by: dream_quality)
- **dream_quality**: Minimum >= 1.0.0 (forced by: dream_standards)

## Interpretation

- If you want to support older versions of a dependency, you need to also
  support older versions of the packages that force it higher.
- Packages marked with `-` don't have a direct dependency on that column's package.
- Packages marked with `[dev]` are dev-dependencies.
