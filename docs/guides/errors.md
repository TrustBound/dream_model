[README](https://hexdocs.pm/dream_model/1.0.0/) > [Guides](https://hexdocs.pm/dream_model/1.0.0/guides/index.html) > Errors

# Errors

Each generated function returns `Result(row, dream_errors.Error(PostgresError))`. `dream_errors.Error` is the shared error of the Dream ecosystem, and `PostgresError` is the cause type of `dream_postgres/error`. Every model has the same error type, so one function of your app can answer the errors of all models. The error is data, with no HTTP status and no text for a user: `NotFound(message, cause)`, `Conflict(message, cause)`, `Invalid(message, cause)`, `Retry(message, cause, after_seconds)`, `Unavailable(message, cause)`, `Timeout(message, cause)` or `Failed(message, cause)`. Your controller picks the status and the text of each case. This guide shows each error, with the exact output of the end-to-end app.

## Table of Contents

- [SQL explanation errors](#sql-explanation-errors)
- [The errors at a glance](#the-errors-at-a-glance)
- [Not found](#not-found)
- [Unique violation](#unique-violation)
- [More than one row](#more-than-one-row)
- [Broken promise](#broken-promise)
- [Infinite value](#infinite-value)
- [A numeric text that is not a number](#a-numeric-text-that-is-not-a-number)
- [Every other failure](#every-other-failure)
- [Answer with the error](#answer-with-the-error)
- [Where to go next](#where-to-go-next)

## SQL explanation errors

An editor using `dream_model/explanation` can match on `dream_errors.get_cause(error)`. Both `start_session` and `load_explanation` return a Dream error with an `AnalysisErrorCause` when they fail. Generated query functions continue to use `PostgresError` directly.

| Cause | Information available to the caller |
| --- | --- |
| `DatabaseError(error)` | The original PostgreSQL cause, including the SQLSTATE when supplied |
| `ServerTooOld(version)` or `ServerTooNew(version)` | The reported server version and which end of the supported range it exceeds |
| `UnreadableVersion(version)` | The exact version string the server supplied |
| `MissingQueryNotice` | PostgreSQL omitted the rewritten query notice |
| `MalformedQueryNotice` or `IncompleteQueryNotice` | The lines have the wrong format or the description ended early |
| `UnexpectedQueryToken(token)` or `InvalidQueryInteger(token)` | The unexpected token, including the value that should have been an integer |
| `QueryCountMismatch(total, returning)` | How many rewritten queries PostgreSQL produced and how many return the result |
| `ColumnMismatch(expected, actual)` | The column counts from analysis and from Describe |
| `RejectedHints(errors)` | The hints that conflict with the schema or statement |

Keep the developer message and token values out of user-facing responses. They may contain parts of the statement.

## The errors at a glance

| When | Error |
| --- | --- |
| `returns: one` gets no row | `NotFound` |
| A unique constraint is violated, with a hint or with none | `Conflict` |
| Another integrity violation, such as a foreign key or a check | `Invalid` |
| A parameter that its codec cannot write, such as a `numeric` text that is not a number | `Invalid` |
| A deadlock or a serialization failure | `Retry` |
| No database connection is available, or the connection is lost | `Unavailable` |
| The database does not answer in time | `Timeout` |
| `returns: one` or `maybe` gets more than one row | `Failed` |
| A `not null` column is NULL, or a `not null elements` array holds a NULL element | `Failed` |
| A time or date column holds infinity | `Failed` |
| Any other failure | `Failed` |

dream_postgres makes each error. Its [Queries](https://hexdocs.pm/dream_postgres/guides/queries.html) guide has the full table, with the SQLSTATE codes of each kind.

Each message starts with `<model>.<function>`: the last part of the module name and the name of the function, for example `user.find`. A message is for developers and logs. It can name tables, constraints and the values of a PostgreSQL error, so never send it to a client.

The functions of `dream_postgres/error` read the cause of an error: `get_constraint_name`, `get_table_name`, `get_column_name`, `get_sql_state` and `get_server_error`. Each one gives `None` when the error does not come from the PostgreSQL server.

The outputs in this guide come from the end-to-end app of dream_model. It prints the kind of an error (`dream_errors.get_kind_name`) and its message (`dream_errors.get_message`). Then it prints the result of `get_constraint_name` and the result of the `violated` function of the model.

A module whose files hint a unique constraint has a constraint type, with one constructor for each constraint that a `-- unique:` hint of any file of the model names. The constructor is the name of the constraint in PascalCase. The function `violated` gives the constructor of the constraint that an error names:

### The constraint type of a model with a hint <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/user.gleam#L38-L42"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
/// The unique constraints that the `-- unique:` hints of this model name.
pub type UserConstraint {
  /// PostgreSQL reported a violation of "users_email_key".
  UsersEmailKey
}
```

### The `violated` <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/user.gleam#L56-L61"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
pub fn violated(error: Error(PostgresError)) -> Option(UserConstraint) {
  case get_constraint_name(error) {
    Some("users_email_key") -> Some(UsersEmailKey)
    Some(_) | None -> None
  }
}
```

A module whose files hint no constraint has no constraint type and no `violated` function. A unique violation is a `Conflict` in every model. The hint adds only the typed name.

dream_model refuses a constraint name that gives no Gleam name, for example a name that starts with a digit. It also refuses a constructor that is the same as another name of the module: a name of the Gleam prelude, a record type of the model, or the constructor of another constraint. The message names the constraint. Rename the constraint in the schema.

## Not found

`returns: one` gives `NotFound` when the statement gives no row. The message names the function: the controller writes the text for the user, for example `User not found`. `returns: maybe` gives `Ok(None)`, and `returns: many` gives `Ok([])`.

### A missing user <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L6"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| user.find of a missing user: not_found user.find: the query returned no row (constraint: None, violated: no hinted constraint)
```

## Unique violation

A violation of a unique constraint, a primary key or a unique index gives `Conflict`. With a `unique` hint, `violated(error)` gives `Some` of the constructor of the constraint, for example `Some(UsersEmailKey)`. A `case` on the constructor names each hinted constraint. Thus a new hint does not compile until the app handles its constraint. The controller writes the text for the user, for example `Email already taken`. For a constraint with no hint, `violated` gives `None`.

### A taken email <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L3"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| user.create of a taken email: conflict user.create: duplicate key value violates unique constraint "users_email_key" (23505, constraint users_email_key) (constraint: Some("users_email_key"), violated: UsersEmailKey)
```

## More than one row

`returns: one` and `returns: maybe` give `Failed` when the statement gives more than one row. The message names the function and the number of rows. Add a condition on a unique column, or `limit 1`, or use `returns: many`.

## Broken promise

A `-- not null:` hint promises that a computed column is never NULL. The generated code then reads the column with a codec that takes no NULL. A NULL gives `Failed` with a message that names the function and the column:

### A sum of no rows <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L30"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| post.total of a user with no posts: failed post.total: column 1 (total) is NULL, and the query reads it as not NULL (constraint: None, violated: the model has no hints)
```

Fix the query, for example with `coalesce(sum(id), 0)`, and remove the hint.

A `-- not null elements:` hint promises that an array has no NULL element. A NULL element gives `Failed` with a message that names the function and the column. A NULL array is not an element: it is `None` when the column can be NULL.

### A NULL element of a promised array <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L50"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| sample.tags with a NULL element: failed sample.tags: column 1 (tags) is NULL, and the query reads it as not NULL (constraint: None, violated: no hinted constraint)
```

Drop the NULL elements in the query with `array_remove(tags, null)`, or remove the hint.

## Infinite value

A `timestamp`, `timestamptz` or `date` column can hold `infinity` or `-infinity`, which a Gleam `Timestamp` or `Date` cannot hold. The function gives `Failed` with a message that names the function, the column and the value:

### The message of each infinite value <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L36-L38"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| sample.get of an infinite timestamp: failed sample.get: column 18 (happened_at) holds infinity, which its codec cannot read (constraint: None, violated: no hinted constraint)
| sample.get of an infinite timestamptz: failed sample.get: column 19 (happened_at_zone) holds -infinity, which its codec cannot read (constraint: None, violated: no hinted constraint)
| sample.get of an infinite date: failed sample.get: column 20 (day) holds infinity, which its codec cannot read (constraint: None, violated: no hinted constraint)
```

The [Types](types.md#infinity) guide shows how to change the query.

## A numeric text that is not a number

A `numeric` parameter is a `String`. The codec checks the text before the query goes to PostgreSQL. A text that is not a number, for example `12,50`, gives `Invalid`. The message names the function and the parameter, with the text that failed:

### A numeric text with a comma <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L46"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| sample.get_amount of text that is not a number: invalid sample.get_amount: parameter $1 could not be written: "12,50" is not a numeric value (constraint: None, violated: no hinted constraint)
```

The texts that the codec accepts are a sign, digits with one optional `.`, an optional exponent such as `e-3`, and `NaN`, `Infinity` and `-Infinity`. An `Invalid` error can also come from a rule of the schema, so check a text from a request in the controller when you want your own message for it.

## Every other failure

A timeout gives `Timeout`, and a pool with no free connection gives `Unavailable`. A deadlock or a serialization failure gives `Retry`: nothing happened, and a new run can succeed. A foreign key, check or exclusion violation gives `Invalid`: the input broke a rule of the schema. Every other error gives `Failed`. Log the message and the cause, but do not send them to the client.

### A delete that a foreign key stops <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L77"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| user.delete of a user with posts: invalid user.delete: update or delete on table "users" violates foreign key constraint "posts_user_id_fkey" on table "posts" (23503, constraint posts_user_id_fkey) (constraint: Some("posts_user_id_fkey"), violated: no hinted constraint)
```

## Answer with the error

The controller matches each case of the error and picks the status and the text. It matches the constructor of the constraint of a `Conflict`, and it sends no message of an error:

### Answer with the user or the error <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/controllers/user_controller.gleam#L15-L66"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
/// Answers with the email of the user, or with the status and the text of
/// the error.
///
/// ```gleam
/// import app/controllers/user_controller.{show}
///
/// pub fn example(id, connection) {
///   show(id, connection)
/// }
/// ```
pub fn show(id: Int, connection: Connection) -> Response {
  case find(id, connection) {
    Ok(found) -> text_response(200, found.email)
    Error(error) -> error_response(error)
  }
}

/// Creates a user and answers with the email, or with a 409 when the email
/// is taken.
///
/// ```gleam
/// import app/controllers/user_controller.{create}
///
/// pub fn example(email, connection) {
///   create(email, connection)
/// }
/// ```
pub fn create(email: String, connection: Connection) -> Response {
  case user.create(email, None, connection) {
    Ok(created) -> text_response(201, created.email)
    Error(error) -> error_response(error)
  }
}

/// The status and the text of each model error. A violation of a unique
/// constraint gives a `Conflict`, and `violated` gives the constructor of
/// `UserConstraint` of a hinted constraint. The match names each
/// constructor, so a new `-- unique:` hint does not compile until the
/// controller handles it.
fn error_response(error: Error(PostgresError)) -> Response {
  case error, violated(error) {
    NotFound(..), _ -> text_response(404, "User not found")
    Conflict(..), Some(UsersEmailKey) ->
      text_response(409, "Email already taken")
    Conflict(..), None -> text_response(409, "Conflict")
    Retry(..), _ | Unavailable(..), _ ->
      text_response(503, "Service unavailable")
    Timeout(..), _ -> text_response(504, "Timed out")
    Invalid(..), _ -> text_response(422, "Invalid input")
    Failed(..), _ -> text_response(500, "Internal server error")
  }
}
```

## Where to go next

- [Hints](hints.md): `unique`, `not null` and `not null elements`
- [Types](types.md): exact numbers, infinity and the other values that a Gleam type cannot hold
