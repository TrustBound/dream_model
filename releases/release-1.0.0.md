# dream_model 1.0.0 Release Notes

**Release Date:** Unreleased

This is the first release of dream_model. It writes the model modules of a Dream app from PostgreSQL `.sql` files. You write one `.sql` file for each query. dream_model analyzes each statement against your database and writes one typed Gleam module for each model folder. Each function returns its error as data, `dream_errors.Error(PostgresError)`, the shared error of the Dream ecosystem, and the controllers of the app map it to a response.

## Key Highlights

- Use `dream_model/explanation` to analyze SQL from an editor or Gleam app. The `dream_model/decision` types explain column nullability and optional inputs. The existing generator still runs with the same command.
- Run `gleam run -m dream_model -- --explain` to see how the schema and query determine each field and parameter type. Generated files stay untouched.
- **One `.sql` file, one typed function**: a record type for the rows, and the parameters as arguments
- **`Option` only where a value can be NULL**: dream_model reads the schema and the analyzed query tree of PostgreSQL
- **Data errors**: `dream_errors.Error` with `NotFound`, `Conflict`, `Invalid`, `Retry`, `Unavailable`, `Timeout` and `Failed`, with no HTTP status. Every model has the same error type. The generated code imports `dream_errors` and `dream_postgres`, and no module of the `dream` package
- **`--check` in CI and a start-up check**: catch a changed `.sql` file and a changed table, with a message that names the query and the column

## What's New

### Models from SQL files

Put the `.sql` files of a model in one folder under `src`. The comment lines at the top are hints.

#### Find one user <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/user/find.sql"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```sql
-- returns: one User
select id, email, nickname from users where id = $1
```

`gleam run -m dream_model` writes `src/app/models/user.gleam`:

#### The function of find.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/user.gleam#L130-L138"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
pub fn find(
  id: Int,
  connection: Connection,
) -> Result(User, Error(PostgresError)) {
  query("select id, email, nickname from users where id = $1")
  |> named("user.find")
  |> parameter(int, id)
  |> one(user_row(), connection)
}
```

### The NULL rules

A result column is `Option` unless a rule proves that it is never NULL: a NOT NULL table column that no outer join or grouping set can empty, `count(...)`, `coalesce(...)` with a last argument that is never NULL, `EXISTS`, `IS NULL`, `IS DISTINCT FROM` and constants. A parameter is `Option` only when the statement stores it straight into a column that accepts NULL in every case: no NOT NULL, domain rule, CHECK, partition rule, partition key, generated column that uses it, BEFORE trigger, row-level security or view `WITH CHECK OPTION`, and a target whose partitions and child tables are all tables. A cast of the parameter to a domain must accept NULL too. A rule that adds queries, such as `DO ALSO`, makes every parameter required. A built-in length coercion around the parameter, such as the one of a `varchar(10)` column, keeps the store straight. A column of a foreign child table is `Option`.

### Hints

`returns`, `unique`, `not null`, `not null elements`, `nullable` and `params`, in the comment block at the top of a file. A hint holds no text for a user: `-- unique: users_email_key` names only the constraint. The old forms `-- unique <name>: <message>` and `-- not found: <text>` are refused with the new form in the message. A type name or a parameter name that the generated module uses itself is refused with the file and the line. A `unique` hint is refused at generation time when another index or constraint of the database has the same name, because PostgreSQL names a violation only by its constraint name.

### Exact numbers, arrays and infinity

A `numeric` is a `String`: the exact text of the number, so `1.50` stays `"1.50"`, and `NaN`, `Infinity` and `-Infinity` come through. A `numeric` parameter is a `String` too, and so is each element of a `numeric[]` parameter.

#### An exact round trip <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L39"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| sample.get_amount of 1.50: Ok(#("1.50", True))
```

An array is `List(Option(T))`, because PostgreSQL never forbids a NULL element. The `-- not null elements: tags` hint gives `List(T)`, and its codec takes no NULL element:

#### A NULL element breaks the promise <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L50"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| sample.tags with a NULL element: failed sample.tags: column 1 (tags) is NULL, and the query reads it as not NULL (constraint: None, violated: no hinted constraint)
```

A `timestamp`, `timestamptz` or `date` value of `infinity` gives `Failed` with a message that names the function, the column and the value:

#### The message of an infinite timestamp <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L36"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| sample.get of an infinite timestamp: failed sample.get: column 18 (happened_at) holds infinity, which its codec cannot read (constraint: None, violated: no hinted constraint)
```

### CI and schema drift

`--check` exits with status 1 when a module is missing, differs from its `.sql` files, or is stale because its folder holds no `.sql` file. Generation removes a stale module and never overwrites a file without the generated header line. Generate and check on the major version of PostgreSQL that production uses: the fingerprint differs between 16, 17, and 18 and newer. Each module holds `schema_fingerprint`, and each model has `queries()`. Give them to `validate_schema` and `validate_queries` of `dream_postgres/boot_check` when the app starts:

#### Compare the models with the database <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/startup.gleam#L16-L59"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
/// Compares the schema fingerprint of each model with the database, then
/// checks each query of each model against the database. It runs no query.
/// An error is the text of each problem, for a log line.
///
/// ```gleam
/// import app/startup.{validate_models}
///
/// pub fn example(connection) {
///   validate_models(connection)
/// }
/// ```
pub fn validate_models(connection: Connection) -> Result(Nil, List(String)) {
  use Nil <- try(validate_fingerprints(connection))
  validate_model_queries(connection)
}

fn validate_fingerprints(connection: Connection) -> Result(Nil, List(String)) {
  validate_schema(
    [
      user.schema_fingerprint,
      post.schema_fingerprint,
      sample.schema_fingerprint,
      oddity.schema_fingerprint,
      clash.schema_fingerprint,
      database_types.schema_fingerprint,
    ],
    connection,
  )
  |> map_error(map(_, format_error))
}

fn validate_model_queries(connection: Connection) -> Result(Nil, List(String)) {
  validate_queries(
    [
      user.queries(),
      post.queries(),
      sample.queries(),
      oddity.queries(),
      clash.queries(),
    ],
    connection,
  )
  |> map_error(map(_, format_error))
}
```

## Testing

- On a Mac13,1, all 3,641 tests passed in 15 minutes 47 seconds of wall time across PostgreSQL 16, 17, 18 and 19, including the check that rejects PostgreSQL 15. The suite covered all 2,782 executable lines in `src`. The documentation checker verified 48 snippets in 34 files. The tests also check the SQL, command and output of the `--explain` guide and the Gleam API for editors.
- In earlier testing, the long fuzz runs analyzed 20,809 random queries on PostgreSQL 16 to 19 with 0 failures.
- The mutation suite exercises 105 mutation definitions in 118 runs across PostgreSQL 16 to 19. A full run first requires 100% source coverage on the unchanged code. Each mutation must change exactly one target and make a test fail. It tests the generated codecs, query list and constraint names. The driver owns the PostgreSQL protocol and error translation.
- The attack tests analyze each statement and then run it on several data sets: a column typed never NULL must never return NULL, and each `Option` parameter must accept NULL
- The end-to-end tests generate the models of `e2e/model_app` on each version, compare them with the checked-in modules, run them against the database, and compare the output

## Upgrading

This is the first release. Add it as a dev dependency:

### The dev dependency of the end-to-end app <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/gleam.toml#L21-L22"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```toml
dream_model = ">= 1.0.0 and < 2.0.0"

```

`gleam add --dev dream_model` writes this line.

### Migration Guide

For editors using the earlier development version of `dream_model/explanation`, update matches on `AnalysisErrorCause`. Replace `UnsupportedVersion` with `ServerTooOld` and `ServerTooNew`. Replace `InvalidResponse` with the specific version, notice, token or query count cases in the [error guide](../docs/guides/errors.md#sql-explanation-errors). Each cause carries the information the editor needs without parsing a message. The outer Dream error categories and messages stay the same.

This is the first Hex release. If you generated models with the earlier Git revision, regenerate every module with `gleam run -m dream_model`. Run against the same PostgreSQL major and schema that the application will use. Update positional calls from `user.find(connection, id)` to `user.find(id, connection)`. Use `user.create(email, nickname, connection)` for inserts. Queries with no SQL parameters still take just the connection. Parameter encoding keeps the SQL placeholder order.

Update the application's start-up checks to `validate_schema(fingerprints, connection)` and `validate_queries(queries, connection)` from Dream Postgres 3. Rebuild callers, then use `gleam run -m dream_model -- --check` to confirm that the generated files are current.

The generator still uses each SQL filename for the function name. The sample app changed these names. Rename a file in your own project only if you want to change that query's name.

| Previous sample name | Current sample name |
| --- | --- |
| `by_user` | `find_by_user` |
| `created_at` | `get_created_at` |
| `echo_amount` | `get_amount` |
| `echo_amounts` | `get_amounts` |
| `echo_edges` | `get_edges` |
| `echo_odd` | `get_odd` |
| `infinite_days` | `get_infinite_days` |
| `infinite_periods` | `get_infinite_periods` |
| `many_labels` | `load_labels` |
| `null_value_pairs` | `get_null_value_pairs` |
| `odd_labels` | `load_odd_labels` |
| `check_models` | `validate_models` |
| `check_fingerprints` | `validate_fingerprints` |
| `check_queries` | `validate_model_queries` |

The app needs `dream_postgres` 3.x and `dream_errors` 2.x as dependencies, because the generated modules import both. It also needs `gleam_time` when a query uses a time or a date, and `dream_uuid` when a query uses a `uuid`.

## Documentation

- [dream_model](https://hexdocs.pm/dream_model) - v1.0.0
- [README](https://github.com/TrustBound/dream_model/blob/main/README.md)
- [Getting started](https://github.com/TrustBound/dream_model/blob/main/docs/guides/getting-started.md)
- [Changelog](https://github.com/TrustBound/dream_model/blob/main/CHANGELOG.md)

## Community

- [Discussions](https://github.com/TrustBound/dream/discussions)
- [Report Issues](https://github.com/TrustBound/dream_model/issues)
- [Contributing Guide](https://github.com/TrustBound/dream_model/blob/main/CONTRIBUTING.md)
