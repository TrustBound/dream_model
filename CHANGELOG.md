# Changelog

All notable changes to `dream_model` will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.0.0] - Unreleased

### Testing

- On a Mac13,1 with Gleam 1.19.2, the full suite took 15 minutes 47 seconds of wall time. All 3,641 tests passed on PostgreSQL 16 through 19 and all 2,782 executable source lines were covered.

### Changed

- Pin Dream Postgres 3 and the development checker to full commits on the release branch. CI checks both sources against the lock and uses the pull request destination to enforce Hex on main.
- Run the release checks on main in a separate verification job. The publishing job checks the tag and commit again and records the checksum returned by Hex.
- Rename the test server for query tree responses to distinguish it from the retired PostgreSQL driver.
- Distinguish old, new and unreadable PostgreSQL versions in SQL explanations. Preserve missing or malformed notices, rejected tokens and query counts as [typed causes](docs/guides/errors.md#sql-explanation-errors). Update pre-release matches on `InvalidResponse` and `UnsupportedVersion`.

- Require `gleam_erlang` from 1.1.0, `simplifile` from 2.7.0 and `tom` from 2.1.0. [Rangefinder](COMPATIBILITY.md) compiled the ten Hex minimums together with the existing Postgres revision.

- Run the mutation suite against the codec generator and current NULL rules. Nightly checks include PostgreSQL 19 and reject missing or ambiguous mutation targets.

- Generated queries now take the connection after the SQL parameters. Regenerate models and update positional callers. See the [pre-release migration guide](releases/release-1.0.0.md#migration-guide).

### Added
- Use `dream_model/explanation` to analyze SQL from an editor or Gleam app. The `dream_model/decision` types explain column nullability and optional inputs. The existing generator still runs with the same command.
- Run `gleam run -m dream_model -- --explain` to see how the schema and query determine each field and parameter type. Generated files stay untouched.
- `gleam run -m dream_model` writes one typed Gleam module for each folder
  of `.sql` files under `src`. Each `.sql` file gives one function, and
  each function returns its error as data,
  `dream_errors.Error(PostgresError)`, with the shared error of the Dream
  ecosystem. Every model has the same error type. No row gives `NotFound`,
  a violation of a unique constraint gives `Conflict`, a timeout gives
  `Timeout`, no free connection gives `Unavailable`, a deadlock gives
  `Retry`, a foreign key, check or exclusion violation gives `Invalid`,
  and every other failure gives `Failed`. Each message is for developers
  and logs.
- Needs `dream_postgres` 3.0.0. The generated code is a pipe of its
  functions: `query`, `named`, `parameter` with a codec, and `one`,
  `maybe_one`, `all` or `affected`. A module has one row reader for each
  record type and no helper function. A statement with no result columns
  returns the number of rows that it changed.
- Each constraint that a `-- unique:` hint of a model names is a
  constructor of the constraint type of the module, in PascalCase:
  `users_email_key` gives `UsersEmailKey` of `UserConstraint`. The type
  covers the hints of every file of the model. The function
  `violated(error)` of the module gives the constructor of the constraint
  that an error names. An app matches each constructor, so a new hint, or
  a misspelled name, does not compile. A model with no hint gets no
  constraint type and no `violated` function. A constraint name that gives
  no Gleam name, or a constructor that another name of the module uses, is
  refused with a message that names the constraint. A record type cannot
  take the name of the constraint type. The generated code imports
  `dream_errors` and `dream_postgres`, so the app needs both as
  dependencies. It also needs `gleam_time` or `dream_uuid` when a query
  uses a type of one of them. The controllers of the app pick the status
  and the text of each error.
- `queries()` in each model: one check for each function. Give the checks
  to `validate_queries` of `dream_postgres/boot_check` at start-up. It runs
  no query, and its error names the query and the parameter or column
  that no longer fits.
- The generated code imports each type, constructor and function that it
  uses with no module, for example `query` and `int`. A name keeps its
  module only when the bare name is the same as a name from SQL, a name of
  the module, or a name that another import also gives. In the last case,
  both imports keep their module.
- `gleam run -m dream_model -- --check` writes nothing, and exits with
  status 1 when a module is missing or differs from its `.sql` files.
- The NULL rules: a column or a parameter is `Option` only when it can be
  NULL. dream_model reads the schema and the analyzed query tree of
  PostgreSQL to decide.
- The hints `returns`, `unique`, `not null`, `not null elements`,
  `nullable` and `params`. `-- unique: users_email_key, users_pkey` names
  only constraints, with no text for a user. The old forms
  `-- unique <name>: <message>` and `-- not found: <text>` are refused,
  with the file, the line and the new form in the message.
- A unique hint whose name another index or constraint of the database
  also has, in any schema, is refused at generation time. PostgreSQL names
  a violation only by its constraint name.
- An array result column is `List(Option(T))`, because PostgreSQL
  never forbids a NULL element. The `-- not null elements: tags` hint
  makes the elements of an array result column `List(T)`. The generated
  code checks the promise on each row, and a NULL element gives a
  `Failed` that names the SQL file and the column. A column that can be NULL stays
  `Option(List(T))`. The hint is refused for a column that is not an
  array, a table column that is not in the result, and an unknown name.
- An array parameter is `List(T)`: the app makes the list, so it knows if
  the list holds a NULL. The `-- nullable elements: tags` hint makes the
  elements of an array parameter `Option`. The hint is refused for a
  parameter that is not an array, an unknown name, and a statement with
  no parameters.
- A `numeric` column or parameter is a `String`: the exact text of the
  number, the same text as `value::text` in PostgreSQL, with its scale,
  its trailing zeros, `NaN`, `Infinity` and `-Infinity`. This also holds
  for an element of an array and a domain over `numeric`. The codec
  checks a parameter, and a text that is not a number gives an `Invalid`
  that names the function and the parameter. This also holds for a bound
  of a range or a multirange, a field of a composite type and a
  `numeric[]` parameter (`List(String)`).
- A `timestamp`, `timestamptz` or `date` value of `infinity` or
  `-infinity` gives a `Failed` that names the function, the column
  and the Gleam type. An infinite bound of a range or a multirange of
  these types gives a `Failed` that names the column too.
- Full PostgreSQL type support. Each type has a Gleam type and one codec
  of `dream_postgres` 3.0.0, which reads a column and writes a parameter.
  dream_model reads the list of codecs from dream_postgres:
  - `uuid` is `Uuid` of `dream_uuid`, `json` and `jsonb` are `Json`,
    `interval` is `Interval` (`infinity` fails with the column name),
    `inet` and `cidr` are `IpNetwork`, `macaddr` and `macaddr8` are
    `MacAddress`, `timetz` is `TimeWithOffset`, and the seven geometric
    types, `tsvector` and `tsquery` have their own types.
  - `bit` and `varbit` are `BitArray`, `tid` is `Tid`, `money`,
    `pg_lsn` and `xid8` are `Int`, and `xml`, `jsonpath` and `"char"` are
    `String`.
  - A range is `Range(T)` of its subtype, a multirange is
    `List(Range(T))`, and a `numrange` is `Range(String)` with
    exact bounds.
  - Each enum and each composite type that a model uses is a type in one
    generated module, `database_types.gleam`, next to the model folders.
    An enum has one constructor for each label, and one codec function. A label whose
    constructor another type has gets the type name before it, and the
    command prints a note. A label with no Gleam name stops the
    generator. A composite type is a record whose fields are each an
    `Option`. The module has one codec function for each composite type,
    which sends the fields in order, also for a composite type in a
    composite type and an array of composite values. A parameter of a
    domain over a composite type, also in an array, takes the record of
    the composite type.
    An anonymous `record` is refused, with the reason.
  - The extension types `citext`, `hstore`, `ltree`, `lquery`,
    `ltxtquery`, `vector`, `halfvec` and `sparsevec` are matched by the name of the extension and the type, in
    any schema. A type with such a name that no extension owns is
    refused.
  - A domain has the type of its base type, also for each new type.
  - Every other type is refused with the type, its extension and a cast,
    for example `shape::text` for `cube`.
- `database_types.gleam` has its own `schema_fingerprint`: the tables of
  each query that uses one of its types, and each composite type.
  `--check` lists it when it differs, and as stale when no model uses it.
  A model folder with the name `database_types` is refused.
- A parameter inside a built-in length coercion, such as the one of a
  `varchar(10)` column, is stored straight: it is `Option` when the column
  accepts NULL.
- `schema_fingerprint` in each module, for `validate_schema` of
  `dream_postgres/boot_check` at start-up. It lists the tables and the types of the
  module: each enum, composite type, range and multirange that its
  queries use, also a type that a query names only in a cast, such as
  `$1::mood`. A change to one of these types changes the fingerprint.
- The settings `database_url_variable` and `models` in
  `[tools.dream_model]` of `gleam.toml`.
- Support for PostgreSQL 16, 17, 18 and 19.

### Fixed after the review of 1.0.0
- A rule that adds queries, for example `DO ALSO`, makes every parameter
  required.
- A cast of a parameter to a domain, and a parameter of a domain type,
  must accept NULL for the parameter to be `Option`. This also holds
  inside a length coercion.
- A parameter is required when its column is in a partition key, when a
  generated column uses the column, when the statement writes through a
  view `WITH CHECK OPTION`, and when the target or one of its partitions
  or child tables is not a table (a view with an `INSTEAD OF` trigger, a
  foreign table).
- A CHECK with a whole-row reference or with no column counts for every
  column. The trigger rule reads row-level `BEFORE` and `INSTEAD OF`
  triggers, the same bits as the fingerprint of dream_postgres.
- A column of a foreign child table or partition is `Option`. A foreign
  table with a NOT NULL or a CHECK column gives the reason of the
  relation kind, because PostgreSQL does not enforce them there.
- Hints come only from the comment block at the top of the file.
- The tables of a module include each view that its statements read, so
  a changed view definition changes the fingerprint. The fingerprint of
  dream_postgres also holds `INSTEAD OF` row triggers, the
  `check_option` of views and the expression of generated columns.
- The generator refuses a type name of the Gleam prelude or of an
  import, two types with one row reader name, a function name that the
  module uses itself, and the parameter name `connection`.
- Generation removes a stale module (its folder holds no `.sql` file),
  and `--check` lists it. The command never overwrites a file without
  the generated header line.
- The URL: `parse_database_url` of dream_postgres reads it, as an app
  does at run time. With no `sslmode`, the connection uses TLS and checks
  the certificate. No message holds the password.
  A cleartext password needs TLS, and SCRAM computes at most 1,000,000
  iterations. A connection that breaks in the middle of a response is
  closed.
- The guides: Getting started, Hints, Why is this column Option?, Types,
  Errors, CI and schema drift, and Command reference.

- A name of any length reads back from PostgreSQL's analyzed query. The
  refusal of a token of 77 bytes or more is gone. The tree connection asks
  for `debug_pretty_print=on`, and `dream_model/postgres/node_dump` reads
  the lines of PostgreSQL's `pretty_format_node_dump` in one pass, with one
  result: it takes out the newlines and indents that the formatter added,
  and puts back the spaces that it dropped after `)` and `}`. A space after
  an escaped `)` or `}` can only end a name before a field label, and the
  count of labels after it decides it. So each notice has exactly one
  reading, and no query is refused for its line breaks.
- A space of a name at a line break was read as a newline. It is a space
  again.
- A UTF-8 character that a line break splits no longer fails the
  connection: a notice keeps its fields as bytes.

### Testing
- All 3,633 tests passed across PostgreSQL 16, 17, 18 and 19, including the check that rejects PostgreSQL 15. The suite covered all 2,775 executable lines in `src`. The documentation checker verified 48 snippets in 34 files. The tests also check the SQL, command and output of the `--explain` guide and the Gleam API for editors.

#### Earlier validation runs

- The constraint types, on PostgreSQL 16, 17, 18 and 19: 3415 tests, 0
  failed, 100.0% line coverage (2765 of 2765 lines). `make check` took
  100 seconds of wall time, with the format check, the build, one
  `gleam test` with the default versions, the docs build and the snippet
  check. The load average was 8 from other work. 12 mutants of the model
  errors ran with their own test modules, each one killed, among them
  the new mutants for each hinted constraint as a constructor and for
  the constructor in the cause of a hinted violation. Same machine as
  below.
- Full type support, on PostgreSQL 16, 17, 18 and 19: 3355 tests, 0
  failed, in 96 seconds of wall time for the format check, the build
  and one `gleam test` with the default versions. Line coverage was
  99.9% (2696 of 2697 lines). The missing line is the refusal of an
  array of a type that is not supported. A new case for `regclass[]`
  covers it, and it passed on each version in a run of its module. The
  load average was 15 from other work. The end-to-end app writes and
  reads a column of each type, with odd labels, an enum with 100
  labels, domains, NULL fields and edge values sent back through
  parameters. 19 new mutants of the type rules were each killed. Same
  machine as below.
- The full test run on PostgreSQL 16, 17, 18 and 19: 2832 tests, 0
  failed, 100.0% line coverage (2273 of 2273 lines). `make check` took 1
  minute 25 seconds of wall time, with the format check, the build, the
  docs build and the snippet check, and the runners report 8 minutes 40
  seconds of test time. The load average was 8 from other work. Mode: one `gleam test` with the default
  versions (16 to 19): the tests that are the same on every version and
  each version are groups that run at the same time, the suites of a
  group one after the other and the end-to-end tests one at a time, with
  the fuzz tests (seeds 101, 202 and 303) and the sqlc corpus test. The
  servers keep their data in memory. Machine: Apple M1 Max, 10 cores,
  64 GB, macOS 26.5.1, OTP 29, Gleam 1.19.2.
- The fuzzer makes random schemas, data and queries, analyzes each query
  and runs it on each data set: a column typed never NULL must never
  return NULL, and each `Option` parameter must accept NULL. The long
  runs with new seeds analyzed 20,809 queries with 0 failures: seed
  48151 on PostgreSQL 16 (5,196 queries), seed 59273 on 17 (5,210),
  seed 61409 on 18 (5,212) and seed 73627 on 19 (5,191).
- The mutation test switches off or widens one rule at a time in a copy
  of the source, and requires failing tests: 76 mutants (77 runs, one
  mutant runs on two versions), each one killed. They cover the NULL
  rules of columns and parameters, each never-NULL construct, the length
  coercion, the ambiguous unique name refusal, array elements as
  `Option`, numeric as exact text, the not null elements hint, the
  model errors (`NotFound`, `Conflict` and its cause, `Timeout`,
  `Unavailable` and the cause of `Failed`)
  and the refusal of the old hint forms. Each
  mutant runs its own test modules first, in 3 workers at the same time:
  a mutant of a NULL rule takes about 16 seconds, and a mutant of the
  generator about 2 seconds, on the same machine.
