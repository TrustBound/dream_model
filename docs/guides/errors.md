[README](https://hexdocs.pm/dream_model/1.0.0/) > [Guides](https://hexdocs.pm/dream_model/1.0.0/guides/index.html) > Errors

# Errors

Each generated function returns `Result(row, dream_errors.Error(<Model>Cause))`, for example `dream_errors.Error(UserCause)` in the module `user`. `dream_errors.Error` is the shared error of the Dream ecosystem. The error is data, with no HTTP status and no text for a user: `NotFound(message)`, `Conflict(message, cause)`, `Timeout(message, cause)`, `Unavailable(message, cause)` or `Failed(message, cause)`. The `cause` is a value of the cause type of the module, and it holds the original `client.QueryError` of the database call. `client` is `dream_postgres/client`. Your controller picks the status and the text of each case. This guide shows each error, with the exact output of the end-to-end app.

## Table of Contents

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

## The errors at a glance

| When | Error | Message |
| --- | --- | --- |
| `returns: one` gets no row | `NotFound` | `<model>.<function> found no row` |
| A `unique` hint names the violated constraint | `Conflict` | `<model>.<function>: the query violated the unique constraint <constraint>` |
| The database does not answer in time | `Timeout` | `<model>.<function>: the database did not answer the query in time` |
| No database connection is available | `Unavailable` | `<model>.<function>: no database connection was available` |
| `returns: one` or `maybe` gets more than one row | `Failed` | `<model>.<function> returned more than one row` |
| A `not null` column is NULL | `Failed` | `the SQL file <file> promised the column <column> is never NULL, and PostgreSQL returned NULL` |
| A `not null elements` array holds a NULL element | `Failed` | `the SQL file <file> promised the elements of <column> are never NULL, and PostgreSQL returned NULL` |
| A time or date column holds infinity | `Failed` | `<model>.<function>: the column <column> holds infinity, which the Gleam type Timestamp cannot hold` |
| A `numeric` parameter is not a number | `Failed` | `<model>.<function>: ` and the PostgreSQL error |
| A foreign key, check or exclusion violation | `Invalid` | `<model>.<function>: the query violated the foreign key constraint <constraint>` (or `check`, `exclusion`) |
| Any other failure | `Failed` | `<model>.<function>: ` and the message of `client.to_error` |

`<model>.<function>` is the last part of the module name and the name of the function, for example `user.find`. A message is for developers and logs. It can name tables, constraints and the values of a PostgreSQL error, so never send it to a client. A `Conflict` of a hinted constraint has the cause `Violated(constraint, error)`. Each other cause is `Query(error)`, with the original `QueryError` of the database call. For more than one row, the error is `client.more_than_one_row(count)`. `NotFound` has no cause.

The outputs in this guide come from the end-to-end app of dream_model. It prints the kind of an error (`dream_errors.kind_name`), its message and its cause. A `Violated` cause shows as its constructor of the constraint type, for example `Violated UsersEmailKey`. Then the output shows the constructor of the `QueryError`, and the name of the constraint of a `ConstraintViolated`, from `client.violated_constraint`.

Each module has a cause type. A module whose files hint a unique constraint also has a constraint type, with one constructor for each constraint that a `-- unique:` hint of any file of the model names. The constructor is the name of the constraint in PascalCase:

### The cause types of a model with a hint <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/user.gleam#L34-L45"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
/// The unique constraints that the `-- unique:` hints of this model name.
pub type UserConstraint {
  UsersEmailKey
}

/// The cause of each error of the functions of this module. A violation
/// of a hinted constraint gives `dream_errors.Conflict` with `Violated`, and
/// each other error of the database has the cause `Query`.
pub type UserCause {
  Violated(constraint: UserConstraint, error: QueryError)
  Query(error: QueryError)
}
```

A module whose files hint no constraint has no constraint type. Its cause type has only `Query`, so every model gives the same API:

### The cause type of a model with no hint <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/post.gleam#L40-L45"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
/// The cause of each error of the functions of this module: the error of
/// the database. The model hints no unique constraint, so a unique violation
/// is `dream_errors.Failed` too.
pub type PostCause {
  Query(error: QueryError)
}
```

dream_model refuses a constraint name that gives no Gleam name, for example a name that starts with a digit. It also refuses a constructor that is the same as another name of the module: a name of the Gleam prelude, `Violated`, `Query`, a record type of the model, or the constructor of another constraint. The message names the constraint. Rename the constraint in the schema.

Each generated module maps a query error with the same helper. `client.to_error` tells a timeout and a lost connection apart from the other errors:

### The error helper of a generated module <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/user.gleam#L241-L268"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
fn query_error_to_error(
  query_error: QueryError,
  query_name: String,
  unique: List(#(String, UserConstraint)),
) -> Error(UserCause) {
  let conflict = unique_violation(violated_constraint(query_error), unique)
  let promise = broken_promise(query_error)
  let infinite = infinite_value(query_error)
  let shared = to_error(query_error)
  let described = query_name <> ": " <> dream_errors.message(shared)
  case conflict, promise, infinite, shared {
    Ok(constraint), _, _, _ ->
      Conflict(described, Violated(constraint:, error: query_error))
    Error(Nil), Ok(message), _, _ -> Failed(message, Query(query_error))
    Error(Nil), Error(Nil), Ok(message), _ ->
      Failed(query_name <> ": " <> message, Query(query_error))
    Error(Nil), Error(Nil), Error(Nil), Timeout(..) ->
      Timeout(described, Query(query_error))
    Error(Nil), Error(Nil), Error(Nil), Unavailable(..) ->
      Unavailable(described, Query(query_error))
    Error(Nil), Error(Nil), Error(Nil), Invalid(..) ->
      Invalid(described, Query(query_error))
    Error(Nil), Error(Nil), Error(Nil), NotFound(..)
    | Error(Nil), Error(Nil), Error(Nil), Conflict(..)
    | Error(Nil), Error(Nil), Error(Nil), Failed(..)
    -> Failed(described, Query(query_error))
  }
}
```

## Not found

`returns: one` gives `NotFound` when the statement gives no row. The message names the function: the controller writes the text for the user, for example `User not found`. `returns: maybe` gives `Ok(None)`, and `returns: many` gives `Ok([])`.

### The row helper of returns: one <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/user.gleam#L179-L192"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
fn single_row(
  returned: Returned(row),
  query_name: String,
) -> Result(row, Error(UserCause)) {
  case returned.rows {
    [row] -> Ok(row)
    [] -> Error(NotFound(query_name <> " found no row"))
    _ ->
      Error(Failed(
        query_name <> " returned more than one row",
        Query(more_than_one_row(returned.count)),
      ))
  }
}
```

### A missing user <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L6"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| user.find of a missing user: not_found user.find found no row
```

## Unique violation

A `unique` hint maps a violation of one of its constraints to `Conflict`, with the cause `Violated(constraint, error)`. `constraint` is the constructor of the constraint, for example `UsersEmailKey`, and `error` is the `QueryError`. A `case` on the constructor names each hinted constraint. Thus a new hint does not compile until the app handles its constraint. The controller writes the text for the user, for example `Email already taken`. A violation of another constraint is not a `Conflict`: see [Every other failure](#every-other-failure).

### A taken email <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L3"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| user.create of a taken email: conflict user.create: the query violated the unique constraint users_email_key (cause: Violated UsersEmailKey, ConstraintViolated of users_email_key)
```

## More than one row

`returns: one` and `returns: maybe` give `Failed` when the statement gives more than one row, with the message `<model>.<function> returned more than one row`. Add a condition on a unique column, or `limit 1`, or use `returns: many`.

## Broken promise

A `-- not null:` hint promises that a computed column is never NULL. The decoder checks the promise on each row. A NULL gives `Failed` with a message that names the file and the column:

### A sum of no rows <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L30"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| post.total of a user with no posts: failed the SQL file src/app/models/post/total.sql promised the column total is never NULL, and PostgreSQL returned NULL (cause: UnexpectedResultType)
```

Fix the query, for example with `coalesce(sum(id), 0)`, and remove the hint.

A `-- not null elements:` hint promises that an array has no NULL element. The decoder checks each element on each row, and a NULL element gives `Failed` with a message that names the file and the column. A NULL array is not an element: it is `None` when the column can be NULL.

### A NULL element of a promised array <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L50"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| sample.tags with a NULL element: failed the SQL file src/app/models/sample/tags.sql promised the elements of tags are never NULL, and PostgreSQL returned NULL (cause: UnexpectedResultType)
```

Drop the NULL elements in the query with `array_remove(tags, null)`, or remove the hint.

## Infinite value

A `timestamp`, `timestamptz` or `date` column can hold `infinity` or `-infinity`, which a Gleam `Timestamp` or `Date` cannot hold. The function gives `Failed` with a message that names the function, the column and the Gleam type:

### The message of each infinite value <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L36-L38"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| sample.get of an infinite timestamp: failed sample.get: the column happened_at holds infinity, which the Gleam type Timestamp cannot hold (cause: UnexpectedResultType)
| sample.get of an infinite timestamptz: failed sample.get: the column happened_at_zone holds -infinity, which the Gleam type Timestamp cannot hold (cause: UnexpectedResultType)
| sample.get of an infinite date: failed sample.get: the column day holds infinity, which the Gleam type Date cannot hold (cause: UnexpectedResultType)
```

The [Types](types.md#infinity) guide shows how to change the query.

## A numeric text that is not a number

A `numeric` parameter is a `String`, and PostgreSQL parses it. A text that is not a number, for example `12,50`, fails with the PostgreSQL error `22P02` (`invalid input syntax for type numeric`). The function gives `Failed`, as for every other database error. The message names the function and the PostgreSQL error, with the text that failed:

### A numeric text with a comma <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L46"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| sample.echo_amount of text that is not a number: failed sample.echo_amount: the database failed the query with invalid_text_representation (22P02): invalid input syntax for type numeric: "12,50" (cause: PostgresqlError)
```

The generated module cannot tell if the text came from a client or from the app, so it does not give a 400. When the text comes from a request, check it in the controller before the call, and answer with your own 400. The texts that PostgreSQL accepts are a sign, digits with one optional `.`, an optional exponent such as `e-3`, and `NaN`, `Infinity` and `-Infinity`, with any case.

## Every other failure

A timeout gives `Timeout`, and a pool with no free connection gives `Unavailable`. A foreign key, check or exclusion violation gives `Invalid`, with the cause `Query(error)`: the input broke a rule of the schema. Every other error gives `Failed`: a unique violation with no hint, a PostgreSQL error, and so on. The message is the name of the function and the message of `client.to_error`. Log the message and the `cause`, but do not send them to the client.

### A delete that a foreign key stops <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L83"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| user.delete of a user with posts: invalid user.delete: the query violated the foreign key constraint posts_user_id_fkey (cause: ConstraintViolated of posts_user_id_fkey)
```

## Answer with the error

The controller matches each case of the error and picks the status and the text. It matches the constructor of the constraint of a `Conflict`, with no `_` case, and it sends no message of an error:

### Answer with the user or the error <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/controllers/user_controller.gleam#L14-L49"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
/// Answers with the email of the user, or with the status and the text of
/// the error.
pub fn show(db: Connection, id: Int) -> Response {
  case find(db, id) {
    Ok(found) -> text_response(200, found.email)
    Error(error) -> error_response(error)
  }
}

/// Creates a user and answers with the email, or with a 409 when the email
/// is taken.
pub fn create(db: Connection, email: String) -> Response {
  case user.create(db, email, None) {
    Ok(created) -> text_response(201, created.email)
    Error(error) -> error_response(error)
  }
}

/// The status and the text of each model error. A violation of a hinted
/// constraint gives a `Conflict` whose cause is `Violated`, with a
/// constructor of `UserConstraint`. The match names each constructor, so a
/// new `-- unique:` hint does not compile until the controller handles it.
fn error_response(error: Error(UserCause)) -> Response {
  case error {
    NotFound(..) -> text_response(404, "User not found")
    Conflict(cause: Violated(constraint:, ..), ..) ->
      case constraint {
        UsersEmailKey -> text_response(409, "Email already taken")
      }
    Conflict(cause: Query(..), ..) -> text_response(409, "Conflict")
    Unavailable(..) -> text_response(503, "Service unavailable")
    Timeout(..) -> text_response(504, "Timed out")
    Invalid(..) -> text_response(422, "Invalid input")
    Failed(..) -> text_response(500, "Internal server error")
  }
}
```

## Where to go next

- [Hints](hints.md): `unique`, `not null` and `not null elements`
- [Types](types.md): exact numbers, infinity and the other values that a Gleam type cannot hold
