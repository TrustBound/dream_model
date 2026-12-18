[README](https://hexdocs.pm/dream_model/1.0.0/) > [Guides](https://hexdocs.pm/dream_model/1.0.0/guides/index.html) > Hints

# Hints

A `.sql` file can start with comment lines that tell dream_model what the generated function returns, which errors it gives, and which values are `Option`. These lines are hints. This guide shows each hint with a real file of the end-to-end app and the function that dream_model writes for it.

## Table of Contents

- [How a hint looks](#how-a-hint-looks)
- [returns](#returns)
- [unique](#unique)
- [not null](#not-null)
- [not null elements](#not-null-elements)
- [nullable elements](#nullable-elements)
- [nullable](#nullable)
- [params](#params)
- [Names that the module uses](#names-that-the-module-uses)
- [Common pitfalls](#common-pitfalls)
- [Where to go next](#where-to-go-next)

## How a hint looks

A hint is a comment line at the top of the file, before the statement: `-- key: value`. Only the comment block at the top counts: the `--` lines and the blank lines before the first other line. A `--` line after the start of the statement is a plain comment, also when it looks like a hint. The keys do not depend on case. A comment line with another key is a plain comment. dream_model refuses a second `returns` hint, and a constraint that two `unique` hints name, with a message that names the file and the line. A later `params` line replaces an earlier one.

| Hint | Effect |
| --- | --- |
| `-- returns: one User` | One row as `User`, or `NotFound` when there is no row |
| `-- returns: maybe User` | `Option(User)` |
| `-- returns: many User` | `List(User)` |
| `-- returns: none` | `Int`, the number of rows that the statement changed, for a statement with no result columns |
| `-- returns: one` | With no type name and one result column: the value of that column |
| `-- returns: many app/models/user.User` | A type of another model |
| `-- unique: users_email_key, users_pkey` | `violated(error)` gives the constructor of each of these unique constraints, for example `UsersEmailKey` |
| `-- not null: total` | A computed column is not `Option`. The codec checks each row |
| `-- not null elements: tags` | The elements of an array column are not `Option`: `List(String)`. The codec checks each row |
| `-- nullable: title` | The column is `Option` |
| `-- params: pattern, nickname?` | The names of the parameters, in order. `?` makes a parameter `Option` |

## returns

`returns` sets how many rows the function gives, and their type. The forms are `one`, `maybe`, `many` and `none`.

### One row

`one` gives the row, or `NotFound` when there is no row. More than one row gives `Failed`.

#### find.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/user/find.sql"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```sql
-- returns: one User
select id, email, nickname from users where id = $1
```

#### The function of find.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/user.gleam#L98-L107"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
/// Generated from find.sql.
pub fn find(
  connection: Connection,
  id: Int,
) -> Result(User, Error(PostgresError)) {
  query("select id, email, nickname from users where id = $1")
  |> named("user.find")
  |> parameter(int, id)
  |> one(user_row(), connection)
}
```

### No row or one row

`maybe` gives `Option`: `None` when there is no row.

#### find_by_email.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/user/find_by_email.sql"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```sql
-- returns: maybe User
select id, email, nickname from users where email = $1
```

#### The function of find_by_email.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/user.gleam#L109-L118"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
/// Generated from find_by_email.sql.
pub fn find_by_email(
  connection: Connection,
  email: String,
) -> Result(Option(User), Error(PostgresError)) {
  query("select id, email, nickname from users where email = $1")
  |> named("user.find_by_email")
  |> parameter(text, email)
  |> maybe_one(user_row(), connection)
}
```

### Every row

`many` gives a `List` of the rows.

#### by_user.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/post/by_user.sql"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```sql
-- returns: many Post
select id, user_id, title, body, published from posts
where user_id = $1 order by id
```

#### The function of by_user.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/post.gleam#L55-L67"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
/// Generated from by_user.sql.
pub fn by_user(
  connection: Connection,
  user_id: Int,
) -> Result(List(Post), Error(PostgresError)) {
  query(
    "select id, user_id, title, body, published from posts
where user_id = $1 order by id",
  )
  |> named("post.by_user")
  |> parameter(int, user_id)
  |> all(post_row(), connection)
}
```

### No hint

A file with no `returns` hint and with result columns gives `many`, with the type of the model folder: `User` for the folder `user`.

#### list.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/user/list.sql"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```sql
select id, email, nickname from users order by id
```

#### The function of list.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/user.gleam#L120-L127"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
/// Generated from list.sql.
pub fn list(
  connection: Connection,
) -> Result(List(User), Error(PostgresError)) {
  query("select id, email, nickname from users order by id")
  |> named("user.list")
  |> all(user_row(), connection)
}
```

A file with no `returns` hint and no result columns gives the number of rows that the statement changed:

#### delete.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/user/delete.sql"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```sql
delete from users where id = $1
```

#### The function of delete.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/user.gleam#L87-L96"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
/// Generated from delete.sql.
pub fn delete(
  connection: Connection,
  id: Int,
) -> Result(Int, Error(PostgresError)) {
  query("delete from users where id = $1")
  |> named("user.delete")
  |> parameter(int, id)
  |> affected(connection)
}
```

### Nothing

`none` gives the number of rows that the statement changed. dream_model refuses `none` for a statement with result columns.

#### rename.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/user/rename.sql"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```sql
-- returns: none
update users set nickname = $2 where id = $1
```

#### The function of rename.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/user.gleam#L129-L140"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
/// Generated from rename.sql.
pub fn rename(
  connection: Connection,
  id: Int,
  nickname: Option(String),
) -> Result(Int, Error(PostgresError)) {
  query("update users set nickname = $2 where id = $1")
  |> named("user.rename")
  |> parameter(int, id)
  |> parameter(nullable(text), nickname)
  |> affected(connection)
}
```

### One value

With no type name and one result column, `one`, `maybe` and `many` give the value of that column, not a record. With more columns, they give the type of the model folder.

#### count.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/user/count.sql"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```sql
-- returns: one
select count(*) as total from users
```

#### The function of count.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/user.gleam#L53-L58"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
/// Generated from count.sql.
pub fn count(connection: Connection) -> Result(Int, Error(PostgresError)) {
  query("select count(*) as total from users")
  |> named("user.count")
  |> one(single(int), connection)
}
```

#### publish.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/post/publish.sql"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```sql
-- returns: maybe
update posts set published = true where id = $1 returning published
```

#### The function of publish.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/post.gleam#L87-L96"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
/// Generated from publish.sql.
pub fn publish(
  connection: Connection,
  id: Int,
) -> Result(Option(Bool), Error(PostgresError)) {
  query("update posts set published = true where id = $1 returning published")
  |> named("post.publish")
  |> parameter(int, id)
  |> maybe_one(single(bool), connection)
}
```

### A type of another model

Name a type of another model by its module and its name. The generated module imports that module and decodes the rows into its type. A `.sql` file of that model must return the type, with the same fields.

#### authors.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/post/authors.sql"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```sql
-- returns: many app/models/user.User
select distinct users.id, users.email, users.nickname
from users join posts on posts.user_id = users.id
where posts.published = $1
order by users.id
```

#### The function of authors.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/post.gleam#L39-L53"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
/// Generated from authors.sql.
pub fn authors(
  connection: Connection,
  published: Bool,
) -> Result(List(User), Error(PostgresError)) {
  query(
    "select distinct users.id, users.email, users.nickname
from users join posts on posts.user_id = users.id
where posts.published = $1
order by users.id",
  )
  |> named("post.authors")
  |> parameter(bool, published)
  |> all(user_user_row(), connection)
}
```

## unique

`unique: <constraint>, <constraint>` gives a typed name to each of these unique constraints, primary keys or unique indexes. A file can have more than one `unique` hint. The module gets a type with one constructor for each constraint that a hint of any file of the model names, in PascalCase: `users_email_key` gives `UsersEmailKey` of the type `UserConstraint`. The module also gets the function `violated(error)`, which gives the constructor of the constraint that an error names. A violation of a unique constraint is a `dream_errors.Conflict`, with a hint or with none. A hint holds no text for a user: the controller matches the constructor, and maps `UsersEmailKey` to a text such as `Email already taken`. The match names each constructor, so a new hint does not compile until the app handles it. For a constraint that no hint names, `violated` gives `None`. The [Errors](errors.md#the-errors-at-a-glance) guide shows the generated type.

### create.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/user/create.sql"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```sql
-- returns: one User
-- unique: users_email_key
insert into users (email, nickname) values ($1, $2)
returning id, email, nickname
```

### The function of create.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/user.gleam#L60-L74"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
/// Generated from create.sql.
pub fn create(
  connection: Connection,
  email: String,
  nickname: Option(String),
) -> Result(User, Error(PostgresError)) {
  query(
    "insert into users (email, nickname) values ($1, $2)
returning id, email, nickname",
  )
  |> named("user.create")
  |> parameter(text, email)
  |> parameter(nullable(text), nickname)
  |> one(user_row(), connection)
}
```

dream_model checks each `unique` hint at generation time:

- The statement must write a table. Otherwise the message is `the statement writes no table, so no unique constraint can fail; remove the hint`.
- The name must be a unique constraint, a primary key or a unique index of a table that the statement writes. The unique indexes of the partitions of that table count too.
- No other index or constraint in the database can have the same name, in any schema. PostgreSQL names a violation only by the name of its constraint, and a constraint name is unique only for one table. A check constraint or a foreign key with the same name on another table, reached through a trigger, a cascade or a CTE, would give this constructor. The message names both objects and says to rename one of them.

### The old forms

An earlier form of the hints held the text of the error: `-- unique users_email_key: Email already taken` and `-- not found: User not found`. dream_model refuses both forms, with a message that names the file and the line:

- `'unique users_email_key: Email already taken' is the old form of the unique hint, and a hint holds no message now; write 'unique: users_email_key' and write the text for the user where the app maps dream_errors.Conflict`
- `the 'not found' hint is gone: no row gives dream_errors.NotFound; remove this line and write the text for the user where the app maps dream_errors.NotFound`

## not null

PostgreSQL cannot tell if most computed values can be NULL. `not null: <column>` promises that a computed result column is never NULL. The column is then not `Option`, and its codec takes no NULL.

### total.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/post/total.sql"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```sql
-- returns: one
-- not null: total
select sum(id)::int as total from posts where user_id = $1
```

### The function of total.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/post.gleam#L107-L116"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
/// Generated from total.sql.
pub fn total(
  connection: Connection,
  user_id: Int,
) -> Result(Int, Error(PostgresError)) {
  query("select sum(id)::int as total from posts where user_id = $1")
  |> named("post.total")
  |> parameter(int, user_id)
  |> one(single(int), connection)
}
```

A NULL breaks the promise. The function then gives `Failed` with the message `post.total: column 1 (total) is NULL, and the query reads it as not NULL`.

dream_model refuses `not null` on a table column, because the schema decides it, and on a computed column that is never NULL by rule, for example `count(*)`.

## not null elements

PostgreSQL never forbids a NULL element in an array, so each element of an array column is an `Option`. `not null elements: <column>, <column>` promises that the elements of these array result columns are never NULL. Each one is then a `List(T)`, and its codec takes no NULL element. The hint is about the elements only. An array column that can be NULL stays `Option`, so here `tags` is an `Option(List(String))`. The hint works on a table column and on a computed column.

### tags.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/sample/tags.sql"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```sql
-- returns: one
-- not null elements: tags
select tags from samples where id = $1
```

### The function of tags.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/sample.gleam#L370-L379"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
/// Generated from tags.sql.
pub fn tags(
  connection: Connection,
  id: Int,
) -> Result(Option(List(String)), Error(PostgresError)) {
  query("select tags from samples where id = $1")
  |> named("sample.tags")
  |> parameter(int, id)
  |> one(single(nullable(array(text))), connection)
}
```

A NULL element breaks the promise. The function then gives `Failed` with a message that names the function and the column.

dream_model refuses the hint, with the file and the line, when a name is not an array result column:

| The name | The message |
| --- | --- |
| A result column that is not an array | `hint 'not null elements: amount' names a column that is not an array: its Gleam type is String; the hint is only for array columns` |
| A column of a table that the statement reads, but does not return | `hint 'not null elements: labels' names public.prices.labels, which is not in the result of the statement; return it, or remove it from the hint (the result columns are id, tags)` |
| No column | `hint 'not null elements: nothing' names an unknown column; the result columns are id, tags` |

## nullable elements

`-- nullable elements:` names array parameters whose elements can be NULL. The app makes the list of a parameter, so a parameter is a `List(T)` by default, with no `Option` elements. With the hint, the parameter is a `List(Option(T))`, and the codec of the element is `nullable(...)`. The hint needs no check at run time, because the wider type is always safe. It is the mirror of `-- not null elements:` for result columns.

### insert.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/sample/insert.sql"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```sql
-- nullable elements: tags
-- returns: one
-- unique: samples_label_index
insert into samples (
  small, big, object, real_number, double_number, amount, label, code,
  short_name, nickname, document, binary_document, feeling, flag, data,
  identifier, happened_at, happened_at_zone, day, clock, tags, scores, rating
) values (
  $1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13, $14, $15, $16, $17,
  $18, $19, $20, $21, $22, $23
)
returning id
```

### The parameters of insert.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/sample.gleam#L262-L263"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
  |> parameter(nullable(array(nullable(text))), tags)
  |> parameter(nullable(array(int)), scores)
```

`tags` has the hint, so it is an `Option(List(Option(String)))`. `scores` has no hint, so it is an `Option(List(Int))`.

dream_model refuses the hint, with the file and the line, when a name is not an array parameter:

| The name | The message |
| --- | --- |
| A parameter that is not an array | `hint 'nullable elements: id' names a parameter that is not an array: its Gleam type is Int; the hint is only for array parameters` |
| No parameter | `hint 'nullable elements: tags' names an unknown parameter; the parameters are id` |
| A statement with no parameters | `hint 'nullable elements: tags' names a parameter, and the statement has no parameters` |

## nullable

`nullable: <column>` makes a result column `Option`, also when the schema says that it is never NULL.

### titles.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/post/titles.sql"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```sql
-- returns: many
-- nullable: title
select title from posts order by id
```

### The function of titles.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/post.gleam#L98-L105"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
/// Generated from titles.sql.
pub fn titles(
  connection: Connection,
) -> Result(List(Option(String)), Error(PostgresError)) {
  query("select title from posts order by id")
  |> named("post.titles")
  |> all(single(nullable(text)), connection)
}
```

## params

Without `params`, a parameter gets the name of the column that it is stored into or compared with, for example `id` for `where id = $1`. `params` names every parameter, in order. A name that ends with `?` makes that parameter `Option`.

### search.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/user/search.sql"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```sql
-- returns: many User
-- params: pattern, nickname?
select id, email, nickname from users
where email like $1 and ($2::text is null or nickname = $2)
order by id
```

### The function of search.sql <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/user.gleam#L142-L157"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
/// Generated from search.sql.
pub fn search(
  connection: Connection,
  pattern: String,
  nickname: Option(String),
) -> Result(List(User), Error(PostgresError)) {
  query(
    "select id, email, nickname from users
where email like $1 and ($2::text is null or nickname = $2)
order by id",
  )
  |> named("user.search")
  |> parameter(text, pattern)
  |> parameter(nullable(text), nickname)
  |> all(user_row(), connection)
}
```

Give a name with `params` when dream_model cannot find one, for example when a parameter is compared with two columns, or with no column.

## Names that the module uses

A generated module defines and imports some names itself. dream_model refuses a hint or a folder that gives one of these names to something else, because the module would not compile. The message names the file, the line and the name.

- **A type name**: a type or constructor of the Gleam prelude (`Bool`, `Int`, `Float`, `String`, `BitArray`, `UtfCodepoint`, `List`, `Result`, `Nil`, `True`, `False`, `Ok`, `Error`) or a name that the module imports (`Option`, `Some`, `None`). A model folder named `list`, `result`, `option` or `error` gives such a type name too.
- **Two types with one row reader**: the row reader of a local type `UserUser` and the row reader of the imported type `user.User` are both `user_user_row`. Rename one of the types.
- **A generated name**: the constraint type `<Model>Constraint` and its constructors. A record type cannot have one of these names.
- **A constraint name**: a constraint of a `unique` hint that gives no Gleam name, for example `9lives_key`. A constraint also cannot give a constructor that the module already uses: a name of the prelude, a record type of the model, or the constructor of another hinted constraint. Rename the constraint in the schema.
- **A function name**: `queries`, `schema_fingerprint`, `violated`, and the name of a row reader of the module, such as `user_row`. Rename the file.
- **A parameter name**: `connection`, and the name of the row reader of the function. A parameter of a composite type also cannot have the name `codec`, `database_types`, `query` or `row`. Choose another name with a `-- params:` hint.

The module imports each other name that it uses with no module, for example `query`, `parameter` and `int`. A name from SQL can be the same as one of these names, for example the function `query` of a file `query.sql`, a parameter `int` or a field `column`. dream_model accepts it. The module then writes that imported name with its module, for example `query.query`, so the module compiles. When two imports give the same name, both keep their module.

## Common pitfalls

- **A hint after the statement.** dream_model reads only the comment block at the top of the file. A `-- params:` or `-- nullable:` line after the first line of the statement changes nothing.
- **A name that the generated module uses.** See [Names that the module uses](#names-that-the-module-uses).
- **A `unique` hint on a SELECT.** A SELECT writes no table, so no unique constraint can fail.
- **`not null` on a table column.** The schema decides a table column. Add a NOT NULL constraint to the column.
- **`not null` on an array to get `List(String)`.** `not null` is about the array, not its elements. Use `not null elements`.
- **`params` with too few names.** `params` names every parameter, in order.

## Where to go next

- [Why is this column Option?](why-option.md): what the generator decides without hints
- [Errors](errors.md): the errors of the hints at run time
- [Types](types.md#arrays): arrays and their elements
- [Command reference](command-reference.md): every message of a refused hint
