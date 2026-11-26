[README](https://hexdocs.pm/dream_model/1.0.0/) > [Guides](https://hexdocs.pm/dream_model/1.0.0/guides/index.html) > Types

# Types

dream_model gives each column and each parameter a Gleam type from its PostgreSQL type. This guide gives the type of each PostgreSQL type, and shows enums, composite types, ranges, the other typed values, the extension types, exact numbers, arrays and the values `infinity` and `-infinity`. It also tells what dream_model does with a type that it refuses.

## Table of Contents

- [The type of each PostgreSQL type](#the-type-of-each-postgresql-type)
- [Enums](#enums)
- [Composite types](#composite-types)
- [Ranges and multiranges](#ranges-and-multiranges)
- [Other typed values](#other-typed-values)
- [Extension types](#extension-types)
- [Exact numbers](#exact-numbers)
- [Arrays](#arrays)
- [Infinity](#infinity)
- [A type that dream_model refuses](#a-type-that-dream_model-refuses)
- [Where to go next](#where-to-go-next)

## The type of each PostgreSQL type

| PostgreSQL | Gleam | Decoder | Value function |
| --- | --- | --- | --- |
| `int2`, `int4`, `int8`, `oid` | `Int` | `decode.int` | `client.int` |
| `money` | `Int`, the count of the smallest unit of `lc_monetary` | `decode.int` | `client.int` |
| `pg_lsn`, `xid8` | `Int` | `decode.int` | `client.int` |
| `float4`, `float8` | `Float` | `decode.float` | `client.float` |
| `numeric` | `String`, the exact text of the number | `client.numeric_text_decoder()` | `client.numeric_text` |
| `text`, `varchar`, `bpchar`, `"char"`, `name`, `xml`, `jsonpath` | `String` | `decode.string` | `client.text` |
| `bool` | `Bool` | `decode.bool` | `client.bool` |
| `bytea` | `BitArray` | `decode.bit_array` | `client.bytea` |
| `bit`, `varbit` | `BitArray`, also with bits after the last whole byte | `client.bit_string_decoder()` | `client.bit_string` |
| `uuid` | `client.Uuid` | `client.uuid_decoder()` | `client.uuid` |
| `json`, `jsonb` | `client.Json` | `client.json_decoder()` | `client.json` |
| `timestamp` | `client.Timestamp` | `client.finite_timestamp(client.timestamp_decoder(), ...)` | `client.timestamp` |
| `timestamptz` | `client.Timestamp` | `client.finite_timestamp(client.timestamp_with_time_zone_decoder(), ...)` | `client.timestamp` |
| `date` | `client.Date` | `client.finite_date(client.calendar_date_decoder(), ...)` | `client.calendar_date` |
| `time` | `client.TimeOfDay` | `client.calendar_time_of_day_decoder()` | `client.calendar_time_of_day` |
| `timetz` | `client.TimeWithOffset` | `client.time_with_offset_decoder()` | `client.time_with_offset` |
| `interval` | `client.Interval` | `client.finite_interval(client.interval_decoder(), ...)` | `client.interval` |
| `inet`, `cidr` | `client.IpNetwork` | `client.ip_network_decoder()` | `client.ip_network` |
| `macaddr`, `macaddr8` | `client.MacAddress` | `client.mac_address_decoder()` | `client.mac_address` |
| `point`, `line`, `lseg`, `box`, `path`, `polygon`, `circle` | `client.Point`, `client.Line`, `client.LineSegment`, `client.Box`, `client.Path`, `client.Polygon`, `client.Circle` | `client.point_decoder()` and the others | `client.point` and the others |
| `tsvector`, `tsquery` | `client.TsVector`, `client.TsQuery` | `client.ts_vector_decoder()`, `client.ts_query_decoder()` | `client.ts_vector`, `client.ts_query` |
| `tid` | `#(Int, Int)` | `client.tid_decoder()` | `client.tid` |
| an enum | a generated custom type in `database_types` | `database_types.<name>_decoder()` | `database_types.<name>` |
| a composite type | a generated record in `database_types`, each field an `Option` | `database_types.<name>_decoder()` | refused as a parameter |
| a range | `client.Range(T)` of its subtype | `client.range_decoder(...)` | `client.range(..., _)` |
| a multirange | `List(client.Range(T))` of its subtype | `client.multirange_decoder(...)` | `client.multirange(..., _)` |
| `citext`, `ltree`, `lquery`, `ltxtquery` of their extensions | `String` | `decode.string` | `client.text` |
| `hstore` of its extension | `Dict(String, Option(String))` | `client.hstore_decoder()` | `client.hstore` |
| an array of a supported type | `List(Option(T))` for a column, `List(T)` for a parameter | `decode.list(decode.optional(...))` | `client.array(..., _)` |
| a domain | the type of its base type | | |

`client.Timestamp`, `client.Date` and `client.TimeOfDay` are the types of `gleam/time`. `client.Uuid` is the type of `youid`. The generated module names them through `dream_postgres/client`, so it imports no `gleam_time` or `youid` module. Add `youid` to the `gleam.toml` of the app when its own code makes or reads a uuid, for example with `uuid.v7()`.

A column that can be NULL is `Option` of the type in the table. The decoder is then `decode.optional(...)`, and the value function of a parameter is `client.nullable(..., value)`.

The `samples` and `oddities` tables of the end-to-end app have a column of each type. The tests generate and run the models on PostgreSQL 16, 17, 18 and 19:

### The samples table <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/schema.sql#L46-L111"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```sql
create table samples (
  id serial primary key,
  small smallint,
  big bigint,
  object oid,
  real_number real,
  double_number double precision,
  amount numeric,
  label varchar(20),
  code char(3),
  short_name name,
  nickname citext,
  document json,
  binary_document jsonb,
  feeling mood,
  flag boolean,
  data bytea,
  identifier uuid,
  happened_at timestamp,
  happened_at_zone timestamptz,
  day date,
  clock time,
  tags text[],
  scores int[],
  rating positive_int,
  span interval,
  address inet,
  network cidr,
  mac macaddr,
  mac8 macaddr8,
  location point,
  boundary line,
  segment lseg,
  area box,
  route path,
  shape polygon,
  ring circle,
  search tsvector,
  question tsquery,
  clock_zone timetz,
  bits bit(3),
  flags varbit,
  row_place tid,
  cash money,
  lsn pg_lsn,
  xid xid8,
  markup xml,
  json_path jsonpath,
  letter "char",
  tree ltree,
  tree_query lquery,
  tree_text ltxtquery,
  during int4range,
  big_during int8range,
  amount_range numrange,
  days daterange,
  period tsrange,
  period_zone tstzrange,
  floats float_range,
  home address,
  place place,
  moods mood[],
  invite invite_role,
  membership membership_role,
  ranges int4range[]
);
```

## Enums

Each enum that a model uses is a custom type in the module `database_types`. dream_model writes one such module next to the model folders, for example `src/app/models/database_types.gleam` for `src/app/models/user` and `src/app/models/post`. Each model of that folder imports its enums from it, so two models that read one enum share one type.

The type has one constructor for each label, in the order of the database. The module also has a function that gives the label of a value, a function that gives the value of a label, the value function of a parameter and the decoder of a column:

### The enum mood <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/database_types.gleam#L469-L504"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
/// The enum mood of the database.
pub type Mood {
  Happy
  Sad
}

/// Returns the label of a value of Mood.
pub fn mood_to_string(value: Mood) -> String {
  case value {
    Happy -> "happy"
    Sad -> "sad"
  }
}

/// Returns the value of Mood of a label, or `Error(Nil)` for a text that is not a label.
pub fn mood_from_string(label: String) -> Result(Mood, Nil) {
  case label {
    "happy" -> Ok(Happy)
    "sad" -> Ok(Sad)
    _ -> Error(Nil)
  }
}

/// Returns the parameter value of a value of Mood.
pub fn mood(value: Mood) -> Value {
  text(mood_to_string(value))
}

/// Decodes a column of the enum mood. A label that the type does not know fails the decoder.
pub fn mood_decoder() -> Decoder(Mood) {
  use label <- then(string)
  case mood_from_string(label) {
    Ok(value) -> success(value)
    Error(Nil) -> failure(Happy, "Mood")
  }
}
```

A decoder fails a label that the type does not know, for example a label that a migration added after the generation:

### A label that the type does not know <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L64"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| sample.get of a label that the type does not know: failed sample.get: a row did not decode: expected Mood, found String at 13 (cause: UnexpectedResultType)
```

The schema fingerprint of each model holds the labels of the enums of its tables, so `client.check_schema` also stops the app with a clear message when a label changes. The module `database_types` has its own `schema_fingerprint`. Give it to `client.check_schema` next to the fingerprints of the models. [CI and schema drift](ci-and-schema-drift.md) shows the call.

### The name of each constructor

dream_model makes a constructor name from each label: `with space` gives `WithSpace`, `it's` gives `ItS` and `kebab-case` gives `KebabCase`. The text of the label stays exact in the functions:

### Labels that are hard to name <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L70-L71"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| oddity.odd_labels: [WithSpace, ItS, NaVe, Upper, KebabCase, Type, OddLabelOk]
| the text of each odd label: ["with space", "it's", "naïve", "UPPER", "kebab-case", "type", "Ok"]
```

The constructors of every type of the module share one name space. When two enums have the same label, or a label gives the name of a composite type or of a constructor of the prelude, each such constructor gets the type name before it, for example `InviteRoleOwner` and `MembershipRoleOwner` for the label `owner` of two enums. The command says so with a note:

```text illustration
note: src/app/models/database_types.gleam: the label 'owner' of the enum invite_role is the constructor InviteRoleOwner, because Owner is the name of another constructor
```

dream_model stops, with the file and the reason, when a label gives no Gleam name (for example `1st`), when two labels of one enum give one name, when an enum has no labels, when two types give one Gleam type name, and when a type name is a type of the prelude, for example `result`.

## Composite types

Each composite type that a model reads is a record in `database_types`. Each field is an `Option`, because PostgreSQL cannot forbid NULL in a field of a composite type. The row type of a table, as in `select u from users u`, gets the same form. A field can be any supported type, also an enum, an array or another composite type:

### The composite type place <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/database_types.gleam#L558-L591"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
/// The composite type place of the database. Each field is an `Option`, because PostgreSQL cannot forbid NULL in a field of a composite type.
pub type Place {
  Place(
    name: Option(String),
    home: Option(Address),
    feeling: Option(Mood),
    tags: Option(List(Option(String))),
    spot: Option(Point),
    amount: Option(String),
  )
}

/// Returns the parameter value of a value of Place: each field in the order of the composite type place, and NULL for a field that is `None`.
pub fn place(value: Place) -> Value {
  composite([
    nullable(text, value.name),
    nullable(address, value.home),
    nullable(mood, value.feeling),
    nullable(array(nullable(text, _), _), value.tags),
    nullable(point, value.spot),
    nullable(numeric_text, value.amount),
  ])
}

/// Decodes a column of the composite type place.
pub fn place_decoder() -> Decoder(Place) {
  use name <- field(0, optional(string))
  use home <- field(1, optional(address_decoder()))
  use feeling <- field(2, optional(mood_decoder()))
  use tags <- field(3, optional(list(optional(string))))
  use spot <- field(4, optional(point_decoder()))
  use amount <- field(5, optional(numeric_text_decoder()))
  success(Place(name:, home:, feeling:, tags:, spot:, amount:))
}
```

The end-to-end app reads a composite type with NULL fields, a NULL composite value, an array of composite values with a NULL element, a composite type in a composite type, an empty array and a domain over a composite type:

### Composite values <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L73"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| oddity.composites: Ok(Composites(Some(Address(None, None, None)), None, Some([Some(Address(Some("a"), None, Some("z"))), None]), Some(Place(Some("cafe"), Some(Address(Some("Elm"), None, None)), Some(Sad), Some([]), Some(Point(0.0, 0.0)), Some("0.10"))), Some([]), Some(Address(Some("x"), None, None))))
```

A composite parameter takes the record. The value function of the type, for example `place` above, sends each field in the order of the type, and NULL for a field that is `None`. A composite type in a composite type and an array of composite values also work as parameters.

dream_postgres sends a composite value only with the type of the composite itself, so dream_model refuses a parameter of a domain over a composite type, also in an array:

`the parameter $1 has the type home_address, or holds it, which is a domain over a composite type, and dream_postgres cannot send a value of such a domain; cast the parameter to the composite type in the SQL, for example $1::my_type`

Cast the parameter to the composite type, for example `$13::address`. PostgreSQL then makes the domain value from the composite value.

An anonymous `record`, as in `select row(1, 'a')`, has no field names and no fixed field types, so dream_model refuses it:

`the column 'pair' is an anonymous record (the PostgreSQL type record): it has no field names and no fixed field types, so it has no Gleam type; select each field as its own column, or cast the row to a composite type, for example pair::my_type`

## Ranges and multiranges

A range is a `client.Range(T)` of its subtype, with a `client.Bound(T)` on each side: `Unbounded`, `Inclusive(value)` or `Exclusive(value)`. The value `empty` is `EmptyRange`. This works for the six built-in ranges and for a range that the app creates. A multirange is a `List(client.Range(T))`.

### The value functions of the ranges <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/sample.gleam#L360-L366"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
  |> parameter(nullable(range(client.int, _), during))
  |> parameter(nullable(range(client.int, _), big_during))
  |> parameter(nullable(range(numeric_text, _), amount_range))
  |> parameter(nullable(range(calendar_date, _), days))
  |> parameter(nullable(range(timestamp, _), period))
  |> parameter(nullable(range(timestamp, _), period_zone))
  |> parameter(nullable(range(client.float, _), floats))
```

PostgreSQL makes a discrete range canonical, so `Range(Unbounded, Inclusive(9_000_000_000))` of an `int8range` comes back as `Range(Unbounded, Exclusive(9_000_000_001))`. A `numrange` is a `Range(String)` with the exact text of each bound, as a `numeric` is. A query with a `numrange` column calls `client.numeric_as_text`.

## Other typed values

`interval`, `inet`, `cidr`, `macaddr`, `macaddr8`, the geometric types, `tsvector`, `tsquery`, `timetz`, `bit`, `varbit` and `tid` each have a type of `dream_postgres/client`:

### The type of a typed_sample row <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/sample.gleam#L87-L132"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
/// A row of typed.sql.
pub type TypedSample {
  TypedSample(
    id: Int,
    span: Option(Interval),
    address: Option(IpNetwork),
    network: Option(IpNetwork),
    mac: Option(MacAddress),
    mac8: Option(MacAddress),
    location: Option(Point),
    boundary: Option(Line),
    segment: Option(LineSegment),
    area: Option(Box),
    route: Option(Path),
    shape: Option(Polygon),
    ring: Option(Circle),
    search: Option(TsVector),
    question: Option(TsQuery),
    clock_zone: Option(TimeWithOffset),
    bits: Option(BitArray),
    flags: Option(BitArray),
    row_place: Option(#(Int, Int)),
    cash: Option(Int),
    lsn: Option(Int),
    xid: Option(Int),
    markup: Option(String),
    json_path: Option(String),
    letter: Option(String),
    tree: Option(String),
    tree_query: Option(String),
    tree_text: Option(String),
    during: Option(Range(Int)),
    big_during: Option(Range(Int)),
    amount_range: Option(Range(String)),
    days: Option(Range(Date)),
    period: Option(Range(Timestamp)),
    period_zone: Option(Range(Timestamp)),
    floats: Option(Range(Float)),
    home: Option(Address),
    place: Option(Place),
    moods: Option(List(Option(Mood))),
    invite: Option(InviteRole),
    membership: Option(MembershipRole),
    ranges: Option(List(Option(Range(Int)))),
  )
}
```

The end-to-end app writes a value of each type and reads it back. It also sends each edge value of `edges.sql` back through a parameter, for example the nil and the max uuid, `-178000000 years`, `0.0.0.0/0`, an empty `tsvector`, an empty bit string, the smallest `money` and the largest `pg_lsn`, and compares the result:

### Each edge value through a parameter <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L77"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| each edge through a parameter: True
```

A `cidr` with bits after its prefix fails in PostgreSQL, and a coordinate that is not finite fails the decoder:

### A cidr with host bits <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L63"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| sample.set_typed of a cidr with host bits: failed sample.set_typed: the database failed the query with invalid_binary_representation (22P03): invalid external "cidr" value (cause: PostgresqlError)
```

## Extension types

An extension type has a different OID in each database. dream_model finds it by the name of its extension and its own name, in any schema. A type with the same name that no extension owns does not match. These types are supported:

| Extension | Type | Gleam |
| --- | --- | --- |
| `citext` | `citext` | `String` |
| `ltree` | `ltree`, `lquery`, `ltxtquery` | `String` |
| `hstore` | `hstore` | `Dict(String, Option(String))` |

A key of an `hstore` value can have no value, which is `None`. A column gives such a key as `None`, and `client.hstore` sends a `None` value as NULL.

### An hstore value with no value <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L80-L81"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| oddity.null_value_pairs: Ok(dict.from_list([#("a", None), #("b", Some("x"))]))
| oddity.insert of an hstore value that is NULL: Ok 2
```

Every other extension type is refused, for example `vector` of pgvector. [A type that dream_model refuses](#a-type-that-dream_model-refuses) tells what to do.

## Exact numbers

A `numeric` value is a `String`: the exact text of the number, the same text as `value::text` in PostgreSQL. A `Float` cannot hold every `numeric`, for example `0.1` or a number with 30 digits, and it loses the scale, so `1.50` became `1.5`. The text keeps every digit, the scale and the trailing zeros, and also `NaN`, `Infinity` and `-Infinity`. Parse the text in the app, for example with a decimal package, when you need to calculate.

This applies to a result column, to a parameter, to an element of an array, to a bound of a range, to a field of a composite type and to a domain over `numeric`. No cast and no hint is necessary. A query with such a result column calls `client.numeric_as_text`, and the decoder is `client.numeric_text_decoder()`. A parameter is sent as text with `client.numeric_text`, and PostgreSQL parses it:

### A numeric parameter and a numeric column <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/sample/echo_amount.sql"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```sql
-- returns: one
-- params: amount
-- not null: exact
select $1::numeric as exact
```

### The generated function <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/sample.gleam#L161-L180"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
/// Generated from echo_amount.sql.
pub fn echo_amount(
  db: Connection,
  amount: String,
) -> Result(String, Error(SampleCause)) {
  "select $1::numeric as exact"
  |> query
  |> parameter(numeric_text(amount))
  |> numeric_as_text
  |> returning(at(
    [0],
    promised_not_null(
      numeric_text_decoder(),
      "src/app/models/sample/echo_amount.sql",
      "exact",
    ),
  ))
  |> execute(db)
  |> one_row("sample.echo_amount", [])
}
```

The end-to-end app sends each text and compares the result with it. Each one comes back exactly:

### Exact round trips <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L39-L45"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| sample.echo_amount of 1.50: Ok(#("1.50", True))
| sample.echo_amount of 123456789012345678901234567890.123456789012345678901234567890: Ok(#("123456789012345678901234567890.123456789012345678901234567890", True))
| sample.echo_amount of 0.000000000000000000000000000000000000000000000000001: Ok(#("0.000000000000000000000000000000000000000000000000001", True))
| sample.echo_amount of -42.10: Ok(#("-42.10", True))
| sample.echo_amount of NaN: Ok(#("NaN", True))
| sample.echo_amount of Infinity: Ok(#("Infinity", True))
| sample.echo_amount of -Infinity: Ok(#("-Infinity", True))
```

A text that is not a number fails in PostgreSQL with the error `22P02` (`invalid input syntax for type numeric`), and the function gives `Failed`, as for every other database error. [Errors](errors.md#a-numeric-text-that-is-not-a-number) tells why, and how to check the text first.

### An array of numeric as a parameter

A `numeric[]` parameter is a `List(String)`. The driver sends the exact text of each element inside the binary array:

### Send an array of numbers <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/sample/echo_amounts.sql"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```sql
-- returns: one
-- params: amounts
select $1::numeric[] as amounts
```

### The generated function of the array <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/sample.gleam#L182-L194"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
/// Generated from echo_amounts.sql.
pub fn echo_amounts(
  db: Connection,
  amounts: List(String),
) -> Result(Option(List(Option(String))), Error(SampleCause)) {
  "select $1::numeric[] as amounts"
  |> query
  |> parameter(array(numeric_text, amounts))
  |> numeric_as_text
  |> returning(at([0], optional(list(optional(numeric_text_decoder())))))
  |> execute(db)
  |> one_row("sample.echo_amounts", [])
}
```

### The array round trip <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L48"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| sample.echo_amounts of a numeric array: Ok(Some([Some("1.50"), Some("123456789012345678901234567890.000001"), Some("NaN")]))
```

## Arrays

PostgreSQL never forbids a NULL element in an array. A NOT NULL constraint on an array column forbids only a NULL array. So each element of a result `List` is an `Option`. An array column that can be NULL is `Option(List(Option(T)))`.

### Read an array <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/sample.gleam#L448"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
  use tags <- field(21, optional(list(optional(string))))
```

A parameter comes from the app, and the app knows if its list holds a NULL. So an array parameter is a `List(T)` by default. The `-- nullable elements:` hint makes it a `List(Option(T))`. In `insert.sql`, `tags` has the hint and `scores` does not:

### Send two arrays <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/sample.gleam#L268-L269"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
  |> parameter(nullable(array(nullable(text, _), _), tags))
  |> parameter(nullable(array(client.int, _), scores))
```

The end-to-end app stores `["a", NULL]` and reads it back:

### A NULL element round trip <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L35"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| array with a NULL element round trip: Ok(True)
```

To get a result `List(String)`, promise that the elements are never NULL with the `-- not null elements:` hint. The generated code checks the promise on each row: a NULL element gives `Failed` with a message that names the file and the column. The hint is only about the elements. A column that can be NULL stays `Option`, so `tags` is an `Option(List(String))`:

### Promise the elements of an array <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/sample/tags.sql"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```sql
-- returns: one
-- not null elements: tags
select tags from samples where id = $1
```

### The generated function of the promise <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/sample.gleam#L377-L395"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
/// Generated from tags.sql.
pub fn tags(
  db: Connection,
  id: Int,
) -> Result(Option(List(String)), Error(SampleCause)) {
  "select tags from samples where id = $1"
  |> query
  |> parameter(client.int(id))
  |> returning(at(
    [0],
    optional(promised_elements_not_null(
      string,
      "src/app/models/sample/tags.sql",
      "tags",
    )),
  ))
  |> execute(db)
  |> one_row("sample.tags", [])
}
```

### A NULL element breaks the promise <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L50-L52"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| sample.tags with a NULL element: failed the SQL file src/app/models/sample/tags.sql promised the elements of tags are never NULL, and PostgreSQL returned NULL (cause: UnexpectedResultType)
| sample.tags with no NULL element: Ok(Some(["a", "b"]))
| sample.tags of a NULL array: Ok(None)
```

[Hints](hints.md#not-null-elements) gives the rules of both hints. To drop the NULL elements instead, use `array_remove(tags, null)` in the query and promise the elements.

## Infinity

A `timestamp`, `timestamptz` or `date` column can hold `'infinity'` and `'-infinity'`, and an `interval` column can hold them on PostgreSQL 17 and later. A `client.Timestamp`, a `client.Date` or a `client.Interval` cannot hold them. The generated decoder fails such a row, and the function gives `Failed`. The message names the function, the column and the Gleam type:

### The message of each infinite value <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L36-L38"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| sample.get of an infinite timestamp: failed sample.get: the column happened_at holds infinity, which the Gleam type Timestamp cannot hold (cause: UnexpectedResultType)
| sample.get of an infinite timestamptz: failed sample.get: the column happened_at_zone holds -infinity, which the Gleam type Timestamp cannot hold (cause: UnexpectedResultType)
| sample.get of an infinite date: failed sample.get: the column day holds infinity, which the Gleam type Date cannot hold (cause: UnexpectedResultType)
```

An infinite bound of a range of `timestamp`, `timestamptz` or `date` values also fails the decoder, also in a multirange. The generated decoder reads such a range with `client.finite_range`, so the message names the column:

### An infinite bound of a range <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L74-L75"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| oddity.infinite_days: failed oddity.infinite_days: the column days holds a range bound of infinity, which the Gleam type Range cannot hold (cause: UnexpectedResultType)
| oddity.infinite_periods: failed oddity.infinite_periods: the column periods holds a range bound of infinity, which the Gleam type Range cannot hold (cause: UnexpectedResultType)
```

If a column can hold infinity, change the query. Skip the infinite rows with `isfinite`:

### Skip the infinite rows <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/test/snippets/types/finite_rows.sql"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```sql
-- returns: many
select id, happened_at from samples
where isfinite(happened_at)
```

Or cast the column to `text`. The field is then `Option(String)`, with the text `infinity` or `-infinity`:

### Read the time as text <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/test/snippets/types/time_as_text.sql"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```sql
-- returns: many
select id, happened_at::text as happened_at from samples
```

## A type that dream_model refuses

dream_model refuses a type that it has no Gleam type for, with the file, the line, the type and a cast. These are an extension type that the table of [Extension types](#extension-types) does not hold, a pseudo-type, and a base type that applications almost never read, for example `regclass`. For a result column, the message is:

`the column 'embedding' has the PostgreSQL type vector of the extension vector, which dream_model does not support; cast it in the SQL to a supported type, for example embedding::text`

Cast the column in the SQL:

### Read a vector as text <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/test/snippets/types/vector_as_text.sql"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```sql
-- returns: many
select id, embedding::text as embedding from embeddings
```

For a parameter, the message is `the parameter $1 has the PostgreSQL type vector of the extension vector, which dream_model does not support; cast it in the SQL from a supported type, for example $1::text::vector`. Write `$1::text::vector` in the SQL, and give the function a `String`.

## Where to go next

- [Hints](hints.md): the `-- not null elements:` and `-- nullable elements:` hints
- [Why is this column Option?](why-option.md): when a type is `Option`
- [Errors](errors.md): the message of an infinite value and the other errors
