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

| PostgreSQL | Gleam | Codec |
| --- | --- | --- |
| `int2`, `int4`, `int8`, `oid` | `Int` | `int` |
| `money` | `Int`, the count of the smallest unit of `lc_monetary` | `money` |
| `pg_lsn` | `Int` | `log_sequence_number` |
| `xid8` | `Int` | `transaction_id` |
| `float4`, `float8` | `Float` | `float` |
| `numeric` | `String`, the exact text of the number | `numeric` |
| `text`, `varchar`, `bpchar`, `"char"`, `name` | `String` | `text` |
| `xml`, `jsonpath` | `String` | `xml`, `json_path` |
| `bool` | `Bool` | `bool` |
| `bytea` | `BitArray` | `bytea` |
| `bit`, `varbit` | `BitArray`, also with bits after the last whole byte | `bit_string` |
| `uuid` | `Uuid` of `dream_uuid` | `uuid` |
| `json`, `jsonb` | `Json` of `dream_postgres/json` | `json`, `jsonb` |
| `timestamp` | `Timestamp` of `gleam/time/timestamp` | `timestamp` |
| `timestamptz` | `Timestamp` of `gleam/time/timestamp` | `timestamp_with_time_zone` |
| `date` | `Date` of `gleam/time/calendar` | `date` |
| `time` | `TimeOfDay` of `gleam/time/calendar` | `time` |
| `timetz` | `TimeWithOffset` of `dream_postgres/time` | `time_with_offset` |
| `interval` | `Interval` of `dream_postgres/time` | `interval` |
| `inet`, `cidr` | `IpNetwork` of `dream_postgres/network` | `ip_network` |
| `macaddr`, `macaddr8` | `MacAddress` of `dream_postgres/network` | `mac_address` |
| `point`, `line`, `lseg`, `box`, `path`, `polygon`, `circle` | `Point`, `Line`, `LineSegment`, `Box`, `Path`, `Polygon`, `Circle` of `dream_postgres/geometry` | `point`, `line`, `line_segment`, `box`, `path`, `polygon`, `circle` |
| `tsvector`, `tsquery` | `TsVector`, `TsQuery` of `dream_postgres/text_search` | `text_search_vector`, `text_search_query` |
| `tid` | `Tid` of `dream_postgres/tid` | `tid` |
| an enum | a generated custom type in `database_types` | `database_types.<name>_codec()` |
| a composite type | a generated record in `database_types`, each field an `Option` | `database_types.<name>_codec()` |
| a range | `Range(T)` of its subtype, of `dream_postgres/range` | `range(...)` |
| a multirange | `List(Range(T))` of its subtype | `multirange(...)` |
| `citext` of its extension | `String` | `text` |
| `ltree`, `lquery`, `ltxtquery` of their extension | `String` | `label_path`, `label_path_query`, `label_path_text_query` |
| `hstore` of its extension | `Dict(String, Option(String))` | `hstore()` |
| `vector`, `halfvec`, `sparsevec` of pgvector | `Vector`, `HalfVector`, `SparseVector` of `dream_postgres/vector` | `vector`, `half_vector`, `sparse_vector` |
| an array of a supported type | `List(Option(T))` for a column, `List(T)` for a parameter | `array(...)` |
| a domain | the type of its base type | the codec of its base type |

Each codec is a value or a function of `dream_postgres/codec`. dream_model reads this table from dream_postgres, so a generated module and the library that runs it always agree. One codec reads a column and writes a parameter.

The generated module imports each type from its own module. Thus the app needs `gleam_time` as a dependency when a query uses a time, a date or a timestamp. It needs `dream_uuid` when a query uses a `uuid`.

A column that can be NULL is `Option` of the type in the table, and its codec is `nullable(...)`.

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

The type has one constructor for each label, in the order of the database. The module also has one codec function for the type. The codec reads a column and writes a parameter:

### The enum mood <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/database_types.gleam#L265-L271"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
/// The enum mood of the database.
pub type Mood {
  /// The PostgreSQL label "happy".
  Happy
  /// The PostgreSQL label "sad".
  Sad
}
```

### The `mood_codec` <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/database_types.gleam#L475-L477"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
pub fn mood_codec() -> Codec(Mood) {
  enum("mood", #(Happy, "happy"), [#(Sad, "sad")])
}
```

The codec fails a label that the type does not know, for example a label that a migration added after the generation:

### A label that the type does not know <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L61"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| sample.get of a label that the type does not know: failed sample.get: column 14 (feeling) could not be read: the label angry is not a label of the codec (constraint: None, violated: no hinted constraint)
```

The schema fingerprint of each model holds the labels of the enums of its tables, so `validate_schema` also stops the app with a clear message when a label changes. `validate_queries` compares the labels of each enum codec with the database too. The module `database_types` has its own `schema_fingerprint`. Give it to `validate_schema` next to the fingerprints of the models. [CI and schema drift](ci-and-schema-drift.md) shows the call.

### The name of each constructor

dream_model makes a constructor name from each label: `with space` gives `WithSpace`, `it's` gives `ItS` and `kebab-case` gives `KebabCase`. The text of the label stays exact in the codec, so each label goes to the database and comes back as it is:

### Labels that are hard to name <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L65-L66"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| oddity.load_odd_labels: [WithSpace, ItS, NaVe, Upper, KebabCase, Type, OddLabelOk]
| each odd label through a parameter: [True, True, True, True, True, True, True]
```

The constructors of every type of the module share one name space. When two enums have the same label, or a label gives the name of a composite type or of a constructor of the prelude, each such constructor gets the type name before it, for example `InviteRoleOwner` and `MembershipRoleOwner` for the label `owner` of two enums. The command says so with a note:

```text illustration
note: src/app/models/database_types.gleam: the label 'owner' of the enum invite_role is the constructor InviteRoleOwner, because Owner is the name of another constructor
```

dream_model stops, with the file and the reason, when a label gives no Gleam name (for example `1st`), when two labels of one enum give one name, when an enum has no labels, when two types give one Gleam type name, and when a type name is a type of the prelude, for example `result`.

## Composite types

Each composite type that a model reads is a record in `database_types`. Each field is an `Option`, because PostgreSQL cannot forbid NULL in a field of a composite type. The row type of a table, as in `select u from users u`, gets the same form. A field can be any supported type, also an enum, an array or another composite type:

### The composite type place <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/database_types.gleam#L291-L302"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
/// The composite type place of the database. Each field is an `Option`, because PostgreSQL cannot forbid NULL in a field of a composite type.
pub type Place {
  /// One value of the PostgreSQL composite type place.
  Place(
    name: Option(String),
    home: Option(Address),
    feeling: Option(Mood),
    tags: Option(List(Option(String))),
    spot: Option(Point),
    amount: Option(String),
  )
}
```

### The `place_codec` <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/database_types.gleam#L508-L530"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
pub fn place_codec() -> Codec(Place) {
  composite(
    "place",
    read: {
      use name <- column(nullable(text))
      use home <- column(nullable(address_codec()))
      use feeling <- column(nullable(mood_codec()))
      use tags <- column(nullable(array(nullable(text))))
      use spot <- column(nullable(point))
      use amount <- column(nullable(numeric))
      row(Place(name:, home:, feeling:, tags:, spot:, amount:))
    },
    write: get_place_fields,
    placeholder: Place(
      name: None,
      home: None,
      feeling: None,
      tags: None,
      spot: None,
      amount: None,
    ),
  )
}
```

### The `get_place_fields` <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/database_types.gleam#L540-L549"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
fn get_place_fields(value: Place) -> List(Field) {
  [
    field(nullable(text), value.name),
    field(nullable(address_codec()), value.home),
    field(nullable(mood_codec()), value.feeling),
    field(nullable(array(nullable(text))), value.tags),
    field(nullable(point), value.spot),
    field(nullable(numeric), value.amount),
  ]
}
```

The end-to-end app reads a composite type with NULL fields, a NULL composite value, an array of composite values with a NULL element, a composite type in a composite type, an empty array and a domain over a composite type:

### Composite values <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L67"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| oddity.composites: Ok(Composites(Some(Address(None, None, None)), None, Some([Some(Address(Some("a"), None, Some("z"))), None]), Some(Place(Some("cafe"), Some(Address(Some("Elm"), None, None)), Some(Sad), Some([]), Some(Point(0.0, 0.0)), Some("0.10"))), Some([]), Some(Address(Some("x"), None, None))))
```

A composite parameter takes the record. The codec of the type, for example `place_codec()` above, sends each field in the order of the type, and NULL for a field that is `None`. A composite type in a composite type and an array of composite values also work as parameters.

A parameter of a domain over a composite type, such as `home_address` over `address`, takes the record of the composite type, also in an array. The `oddity.insert` query of the end-to-end app sends `$13` to the column `home` of the type `home_address` with no cast.

An anonymous `record`, as in `select row(1, 'a')`, has no field names and no fixed field types, so dream_model refuses it:

`the column 'pair' is an anonymous record (the PostgreSQL type record): it has no field names and no fixed field types, so it has no Gleam type; select each field as its own column, or cast the row to a composite type, for example pair::my_type`

## Ranges and multiranges

A range is a `Range(T)` of its subtype, with a `Bound(T)` on each side: `Unbounded`, `Inclusive(value)` or `Exclusive(value)`. The value `empty` is `EmptyRange`. This works for the six built-in ranges and for a range that the app creates. A multirange is a `List(Range(T))`. Both types are in `dream_postgres/range`.

### The codecs of the ranges <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/sample.gleam#L413-L419"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
  |> parameter(nullable(range(int)), during)
  |> parameter(nullable(range(int)), big_during)
  |> parameter(nullable(range(numeric)), amount_range)
  |> parameter(nullable(range(date)), days)
  |> parameter(nullable(range(timestamp)), period)
  |> parameter(nullable(range(timestamp_with_time_zone)), period_zone)
  |> parameter(nullable(range(float)), floats)
```

PostgreSQL makes a discrete range canonical, so `Range(Unbounded, Inclusive(9_000_000_000))` of an `int8range` comes back as `Range(Unbounded, Exclusive(9_000_000_001))`. A `numrange` is a `Range(String)` with the exact text of each bound, as a `numeric` is.

## Other typed values

`interval`, `inet`, `cidr`, `macaddr`, `macaddr8`, the geometric types, `tsvector`, `tsquery`, `timetz`, `bit`, `varbit` and `tid` each have a type of dream_postgres:

### The type of a typed_sample row <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/sample.gleam#L91-L137"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
/// A row of typed.sql.
pub type TypedSample {
  /// One row returned by typed.sql.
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
    row_place: Option(Tid),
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

### Each edge value through a parameter <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L71"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| each edge through a parameter: True
```

The codec refuses a `cidr` with bits after its prefix before the query runs. It also fails a coordinate that is not finite:

### A cidr with host bits and a point with NaN <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L59-L60"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| sample.set_typed of a cidr with host bits: invalid sample.set_typed: parameter $4 could not be written: 10.0.0.1/8 has bits set right of its prefix, which cidr does not take (constraint: None, violated: no hinted constraint)
| sample.typed of a point with NaN: failed sample.typed: column 7 (location) holds NaN, which its codec cannot read (constraint: None, violated: no hinted constraint)
```

## Extension types

An extension type has a different OID in each database. dream_model finds it by the name of its extension and its own name, in any schema. A type with the same name that no extension owns does not match. These types are supported:

| Extension | Type | Gleam |
| --- | --- | --- |
| `citext` | `citext` | `String` |
| `ltree` | `ltree`, `lquery`, `ltxtquery` | `String` |
| `hstore` | `hstore` | `Dict(String, Option(String))` |
| `vector` (pgvector) | `vector`, `halfvec`, `sparsevec` | `Vector`, `HalfVector`, `SparseVector` |

A key of an `hstore` value can have no value, which is `None`. A column gives such a key as `None`, and the codec sends a `None` value as NULL.

### An hstore value with no value <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L74-L75"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| oddity.get_null_value_pairs: Ok(dict.from_list([#("a", None), #("b", Some("x"))]))
| oddity.insert of an hstore value that is NULL: Ok 2
```

Every other extension type is refused, for example `cube` of the extension cube. [A type that dream_model refuses](#a-type-that-dream_model-refuses) tells what to do.

## Exact numbers

A `numeric` value is a `String`: the exact text of the number, the same text as `value::text` in PostgreSQL. A `Float` cannot hold every `numeric`, for example `0.1` or a number with 30 digits, and it loses the scale, so `1.50` became `1.5`. The text keeps every digit, the scale and the trailing zeros, and also `NaN`, `Infinity` and `-Infinity`. Parse the text in the app, for example with a decimal package, when you need to calculate.

This applies to a result column, to a parameter, to an element of an array, to a bound of a range, to a field of a composite type and to a domain over `numeric`. No cast and no hint is necessary. The codec is `numeric`, for a column and for a parameter:

### A numeric parameter and a numeric column <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/sample/get_amount.sql"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```sql
-- returns: one
-- params: amount
-- not null: exact
select $1::numeric as exact
```

### The generated function <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/sample.gleam#L217-L225"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
pub fn get_amount(
  amount: String,
  connection: Connection,
) -> Result(String, Error(PostgresError)) {
  query("select $1::numeric as exact")
  |> named("sample.get_amount")
  |> parameter(numeric, amount)
  |> one(single(numeric), connection)
}
```

The end-to-end app sends each text and compares the result with it. Each one comes back exactly:

### Exact round trips <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L39-L45"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| sample.get_amount of 1.50: Ok(#("1.50", True))
| sample.get_amount of 123456789012345678901234567890.123456789012345678901234567890: Ok(#("123456789012345678901234567890.123456789012345678901234567890", True))
| sample.get_amount of 0.000000000000000000000000000000000000000000000000001: Ok(#("0.000000000000000000000000000000000000000000000000001", True))
| sample.get_amount of -42.10: Ok(#("-42.10", True))
| sample.get_amount of NaN: Ok(#("NaN", True))
| sample.get_amount of Infinity: Ok(#("Infinity", True))
| sample.get_amount of -Infinity: Ok(#("-Infinity", True))
```

A text that is not a number fails in the codec, before the query runs, and the function gives `Invalid`. [Errors](errors.md#a-numeric-text-that-is-not-a-number) shows the message.

### An array of numeric as a parameter

A `numeric[]` parameter is a `List(String)`, with the exact text of each element:

### Send an array of numbers <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/sample/get_amounts.sql"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```sql
-- returns: one
-- params: amounts
select $1::numeric[] as amounts
```

### The generated function of the array <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/sample.gleam#L236-L244"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
pub fn get_amounts(
  amounts: List(String),
  connection: Connection,
) -> Result(Option(List(Option(String))), Error(PostgresError)) {
  query("select $1::numeric[] as amounts")
  |> named("sample.get_amounts")
  |> parameter(array(numeric), amounts)
  |> one(single(nullable(array(nullable(numeric)))), connection)
}
```

### The array round trip <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L48"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| sample.get_amounts of a numeric array: Ok(Some([Some("1.50"), Some("123456789012345678901234567890.000001"), Some("NaN")]))
```

## Arrays

PostgreSQL never forbids a NULL element in an array. A NOT NULL constraint on an array column forbids only a NULL array. So each element of a result `List` is an `Option`. An array column that can be NULL is `Option(List(Option(T)))`.

### Read an array <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/sample.gleam#L748"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
  use tags <- column(nullable(array(nullable(text))))
```

A parameter comes from the app, and the app knows if its list holds a NULL. So an array parameter is a `List(T)` by default. The `-- nullable elements:` hint makes it a `List(Option(T))`. In `insert.sql`, `tags` has the hint and `scores` does not:

### Send two arrays <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/sample.gleam#L313-L314"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
  |> parameter(nullable(array(nullable(text))), tags)
  |> parameter(nullable(array(int)), scores)
```

The end-to-end app stores `["a", NULL]` and reads it back:

### A NULL element round trip <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L35"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| array with a NULL element round trip: Ok(True)
```

To get a result `List(String)`, promise that the elements are never NULL with the `-- not null elements:` hint. The codec of the elements then takes no NULL: a NULL element gives `Failed` with a message that names the function and the column. The hint is only about the elements. A column that can be NULL stays `Option`, so `tags` is an `Option(List(String))`:

### Promise the elements of an array <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/sample/tags.sql"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```sql
-- returns: one
-- not null elements: tags
select tags from samples where id = $1
```

### The generated function of the promise <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/sample.gleam#L438-L446"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```gleam
pub fn tags(
  id: Int,
  connection: Connection,
) -> Result(Option(List(String)), Error(PostgresError)) {
  query("select tags from samples where id = $1")
  |> named("sample.tags")
  |> parameter(int, id)
  |> one(single(nullable(array(text))), connection)
}
```

### A NULL element breaks the promise <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L50-L52"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| sample.tags with a NULL element: failed sample.tags: column 1 (tags) is NULL, and the query reads it as not NULL (constraint: None, violated: no hinted constraint)
| sample.tags with no NULL element: Ok(Some(["a", "b"]))
| sample.tags of a NULL array: Ok(None)
```

[Hints](hints.md#not-null-elements) gives the rules of both hints. To drop the NULL elements instead, use `array_remove(tags, null)` in the query and promise the elements.

## Infinity

A `timestamp`, `timestamptz` or `date` column can hold `'infinity'` and `'-infinity'`, and an `interval` column can hold them on PostgreSQL 17 and later. A `Timestamp`, a `Date` or an `Interval` cannot hold them. The codec fails such a row, and the function gives `Failed`. The message names the function, the column and the value:

### The message of each infinite value <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L36-L38"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| sample.get of an infinite timestamp: failed sample.get: column 18 (happened_at) holds infinity, which its codec cannot read (constraint: None, violated: no hinted constraint)
| sample.get of an infinite timestamptz: failed sample.get: column 19 (happened_at_zone) holds -infinity, which its codec cannot read (constraint: None, violated: no hinted constraint)
| sample.get of an infinite date: failed sample.get: column 20 (day) holds infinity, which its codec cannot read (constraint: None, violated: no hinted constraint)
```

An infinite bound of a range of `timestamp`, `timestamptz` or `date` values also fails the codec, also in a multirange. The message names the column:

### An infinite bound of a range <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/expected_output.txt#L68-L69"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```text
| oddity.get_infinite_days: failed oddity.get_infinite_days: column 1 (days) holds infinity, which its codec cannot read (constraint: None, violated: the model has no hints)
| oddity.get_infinite_periods: failed oddity.get_infinite_periods: column 1 (periods) holds infinity, which its codec cannot read (constraint: None, violated: the model has no hints)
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

`the column 'shape' has the PostgreSQL type cube of the extension cube, which dream_model does not support; cast it in the SQL to a supported type, for example shape::text`

Cast the column in the SQL:

### Read a cube as text <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/test/snippets/types/cube_as_text.sql"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>

```sql
-- returns: many
select id, shape::text as shape from shapes
```

For a parameter, the message is `the parameter $1 has the PostgreSQL type cube of the extension cube, which dream_model does not support; cast it in the SQL from a supported type, for example $1::text::cube`. Write `$1::text::cube` in the SQL, and give the function a `String`.

## Where to go next

- [Hints](hints.md): the `-- not null elements:` and `-- nullable elements:` hints
- [Why is this column Option?](why-option.md): when a type is `Option`
- [Errors](errors.md): the message of an infinite value and the other errors
