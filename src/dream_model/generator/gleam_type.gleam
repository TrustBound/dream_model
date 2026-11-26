//// The Gleam type of each PostgreSQL type that generated code supports,
//// with the decoder that reads it and the value function that sends it.
////
//// | PostgreSQL | Gleam |
//// | --- | --- |
//// | `int2`, `int4`, `int8`, `oid`, `money`, `pg_lsn`, `xid8` | `Int` |
//// | `float4`, `float8` | `Float` |
//// | `numeric` | `String`, the exact text of `value::text` (`client.numeric_text_decoder()`) |
//// | `text`, `varchar`, `bpchar`, `"char"`, `name`, `xml`, `jsonpath` | `String` |
//// | `bool` | `Bool` |
//// | `bytea` | `BitArray` |
//// | `bit`, `varbit` | `BitArray` (`client.bit_string`), also with bits after the last whole byte |
//// | `uuid` | `client.Uuid` |
//// | `json`, `jsonb` | `client.Json` |
//// | `timestamp`, `timestamptz` | `client.Timestamp` (`timestamptz` is read with `client.timestamp_with_time_zone_decoder()`) |
//// | `date` | `client.Date` |
//// | `time` | `client.TimeOfDay` |
//// | `timetz` | `client.TimeWithOffset` |
//// | `interval` | `client.Interval` |
//// | `inet`, `cidr` | `client.IpNetwork` |
//// | `macaddr`, `macaddr8` | `client.MacAddress` |
//// | `point`, `line`, `lseg`, `box`, `path`, `polygon`, `circle` | `client.Point`, `client.Line`, `client.LineSegment`, `client.Box`, `client.Path`, `client.Polygon`, `client.Circle` |
//// | `tsvector`, `tsquery` | `client.TsVector`, `client.TsQuery` |
//// | `tid` | `#(Int, Int)` |
//// | a range | `client.Range(T)` of its subtype |
//// | a multirange | `List(client.Range(T))` of its subtype |
//// | an enum | a generated custom type in the module `database_types` |
//// | a composite type | a generated record in the module `database_types`, each field an `Option` |
//// | `citext`, `ltree`, `lquery`, `ltxtquery` of their extensions | `String` |
//// | `hstore` of its extension | `Dict(String, Option(String))` |
//// | an array of a supported type | `List(Option(T))` for a result, `List(T)` for a parameter |
////
//// A domain has the type of its base type. An extension type is found by
//// the name of its extension and its own name, in any schema. Every other
//// type is refused, with the reason.
////
//// A query with a `numeric` result column, also in an array, a range, a
//// multirange, a composite type or a domain, reads each `numeric` value as text
//// (`client.numeric_as_text`). A `numeric` parameter is sent as text
//// (`client.numeric_text`), and the driver sends the same text exactly
//// inside an array or a range.
////
//// PostgreSQL never forbids a NULL element in an array, so each element of
//// a result `List` is an `Option`, unless a `-- not null elements:` hint
//// promised that the elements are never NULL. A parameter comes from the
//// app, so its elements are not `Option`, unless a `-- nullable
//// elements:` hint asks for it. A `timestamp`, `timestamptz`, `date` or
//// `interval` value can be `infinity` or `-infinity`, which the Gleam type
//// cannot hold: the decoder fails such a value with a message that names
//// the column.

import dream_model/generator/name.{to_type_name, to_value_name}
import dream_model/nullability.{type AnalysisError, type Analyzer, execute}
import gleam/dict.{type Dict, from_list, get, new}
import gleam/int.{parse, to_string}
import gleam/list.{
  any, contains, drop, filter, filter_map, find, find_map, first, flat_map, sort,
  unique,
}
import gleam/option.{type Option, Some, to_result}
import gleam/result.{replace_error, try}
import gleam/string.{compare, join}

/// A Gleam type of a column or a parameter.
pub type GleamType {
  IntType
  FloatType
  /// A `numeric`: a `String`, the exact text of the number, read with
  /// `client.numeric_text_decoder()`.
  NumericType
  StringType
  BoolType
  BitArrayType
  /// A `timestamp`.
  TimestampType
  /// A `timestamptz`: the same Gleam type as a `timestamp`, read with
  /// another decoder.
  TimestampWithTimeZoneType
  DateType
  TimeOfDayType
  /// An `interval`: `client.Interval`, read with `client.finite_interval`.
  IntervalType
  /// A type of `dream_postgres/client` with a value function and a
  /// decoder of one name, for example `uuid` and `uuid_decoder`.
  ClientType(type_text: String, function: String)
  ListType(element: GleamType)
  /// A range of the subtype `element`: `client.Range(T)`.
  RangeType(element: GleamType)
  /// A multirange of the subtype `element`: `List(client.Range(T))`.
  MultirangeType(element: GleamType)
  /// An enum: a custom type of the module `database_types`.
  EnumType(definition: EnumDefinition)
  /// A composite type: a record of the module `database_types`.
  CompositeType(definition: CompositeDefinition)
}

/// A type that the module `database_types` holds.
pub type Generated {
  GeneratedEnum(definition: EnumDefinition)
  GeneratedRecord(definition: CompositeDefinition)
}

/// An enum of the database.
pub type EnumDefinition {
  EnumDefinition(
    /// The name as `format_type` writes it, for example `public.mood`.
    sql_name: String,
    /// The Gleam type name, for example `Mood`.
    type_name: String,
    /// The labels, in their order in the database.
    labels: List(String),
  )
}

/// A composite type of the database.
pub type CompositeDefinition {
  CompositeDefinition(
    /// The name as `format_type` writes it, for example `address`.
    sql_name: String,
    /// The Gleam type name, for example `Address`.
    type_name: String,
    /// The relation of the type, as `schema.name` with quotes where
    /// needed, for the schema fingerprint.
    relation: String,
    /// The fields in their order: the Gleam name and the type.
    fields: List(#(String, GleamType)),
  )
}

/// Why a type has no Gleam type.
pub type Refusal {
  /// A type that dream_model does not support. `extension` is the name of
  /// the extension that owns the type, or "".
  Unsupported(name: String, extension: String)
  /// An anonymous `record`, as `row(1, 'a')` gives.
  AnonymousRecord
  /// An enum or a composite type whose name gives no Gleam type name.
  BadTypeName(sql_name: String)
  /// An enum with no labels.
  NoLabels(sql_name: String)
  /// A label of an enum that gives no Gleam name.
  BadLabel(sql_name: String, label: String)
  /// Two labels of an enum that give the same Gleam name.
  SameVariant(sql_name: String, first: String, second: String, variant: String)
  /// A field of a composite type that gives no Gleam name, or a name that
  /// the generated decoder uses.
  BadField(sql_name: String, field: String)
  /// Two fields of a composite type that give the same Gleam name.
  SameField(sql_name: String, first: String, second: String)
  /// A field of a composite type whose type is refused.
  InField(sql_name: String, field: String, refusal: Refusal)
}

/// The catalog facts of one PostgreSQL type.
pub type TypeFacts {
  TypeFacts(
    name: String,
    schema: String,
    /// `typtype`: `b` base, `d` domain, `e` enum, and so on.
    kind: String,
    /// `typcategory`: `A` for an array.
    category: String,
    element: Int,
    base: Int,
    /// The name as `format_type` writes it, for example `interval`.
    display_name: String,
    /// The name of the extension that owns the type, or "".
    extension: String,
    /// The send function (`typsend`), which names the codec of the driver.
    send: String,
    /// The subtype of a range or a multirange, or 0.
    subtype: Int,
    /// The relation of a composite type as `schema.name`, or "".
    relation: String,
    /// The name as `quote_ident(schema).quote_ident(name)`, for example
    /// `public.mood`, as the schema fingerprint names a type.
    qualified: String,
    /// The labels of an enum, in order.
    labels: List(String),
    /// The fields of a composite type, in order: the name and the type.
    fields: List(#(String, Int)),
  )
}

/// The facts of the types read so far, by oid.
pub type Types =
  Dict(Int, TypeFacts)

const types_sql =
  "with recursive types(oid) as (
  select oid from unnest($1::pg_catalog.oid[]) as oid
  union
  select next.oid from types
  join pg_catalog.pg_type t on t.oid = types.oid
  left join pg_catalog.pg_range r on r.rngtypid = t.oid
  left join pg_catalog.pg_range m on m.rngmultitypid = t.oid
  cross join lateral (
    select t.typelem
    union all select t.typbasetype
    union all select r.rngsubtype
    union all select m.rngsubtype
    union all select a.atttypid from pg_catalog.pg_attribute a
      where t.typtype = 'c' and a.attrelid = t.typrelid and a.attnum > 0
        and not a.attisdropped
  ) as next(oid)
  where next.oid is not null and next.oid <> 0
)
select t.oid, t.typname, n.nspname, t.typtype, t.typcategory, t.typelem,
  t.typbasetype, pg_catalog.format_type(t.oid, null),
  coalesce((
    select e.extname from pg_catalog.pg_depend d
    join pg_catalog.pg_extension e on e.oid = d.refobjid
    where d.classid = 'pg_catalog.pg_type'::pg_catalog.regclass
      and d.objid = t.oid
      and d.refclassid = 'pg_catalog.pg_extension'::pg_catalog.regclass
      and d.deptype = 'e'
  ), ''),
  t.typsend::pg_catalog.text, coalesce(r.rngsubtype, m.rngsubtype, 0),
  case when t.typtype = 'c'
    then pg_catalog.quote_ident(cn.nspname) || '.' || pg_catalog.quote_ident(c.relname)
    else '' end,
  pg_catalog.quote_ident(n.nspname) || '.' || pg_catalog.quote_ident(t.typname)
from types
join pg_catalog.pg_type t on t.oid = types.oid
join pg_catalog.pg_namespace n on n.oid = t.typnamespace
left join pg_catalog.pg_range r on r.rngtypid = t.oid
left join pg_catalog.pg_range m on m.rngmultitypid = t.oid
left join pg_catalog.pg_class c on c.oid = t.typrelid
left join pg_catalog.pg_namespace cn on cn.oid = c.relnamespace"

/// The labels of the enums and the fields of the composite types, in
/// order.
const members_sql =
  "select e.enumtypid::pg_catalog.text, 'label', e.enumlabel::pg_catalog.text,
  '0', e.enumsortorder::pg_catalog.float8 as position
from pg_catalog.pg_enum e
where e.enumtypid = any($1::pg_catalog.oid[])
union all
select t.oid::pg_catalog.text, 'field', a.attname::pg_catalog.text,
  a.atttypid::pg_catalog.text, a.attnum::pg_catalog.float8
from pg_catalog.pg_type t
join pg_catalog.pg_attribute a on a.attrelid = t.typrelid
where t.oid = any($1::pg_catalog.oid[]) and t.typtype = 'c'
  and a.attnum > 0 and not a.attisdropped
order by 1, 5"

const integer_names = ["int2", "int4", "int8", "oid", "money", "pg_lsn", "xid8"]

const float_names = ["float4", "float8"]

const string_names = [
  "text", "varchar", "bpchar", "char", "name", "xml", "jsonpath",
]

/// The types of `dream_postgres/client` with a value function and a
/// decoder of one name: the PostgreSQL names, the Gleam type and the
/// function.
const client_types = [
  #(["uuid"], "client.Uuid", "uuid"),
  #(["json", "jsonb"], "client.Json", "json"),
  #(["inet", "cidr"], "client.IpNetwork", "ip_network"),
  #(["macaddr", "macaddr8"], "client.MacAddress", "mac_address"),
  #(["point"], "client.Point", "point"),
  #(["line"], "client.Line", "line"),
  #(["lseg"], "client.LineSegment", "line_segment"),
  #(["box"], "client.Box", "box"),
  #(["path"], "client.Path", "path"),
  #(["polygon"], "client.Polygon", "polygon"),
  #(["circle"], "client.Circle", "circle"),
  #(["tsvector"], "client.TsVector", "ts_vector"),
  #(["tsquery"], "client.TsQuery", "ts_query"),
  #(["timetz"], "client.TimeWithOffset", "time_with_offset"),
  #(["bit", "varbit"], "BitArray", "bit_string"),
  #(["tid"], "#(Int, Int)", "tid"),
]

/// The extension types: the extension, the type, its send function and
/// its Gleam type. The driver finds a codec by the send function, so a
/// type with another send function is refused.
const extension_types = [
  #("citext", "citext", "citextsend", StringType),
  #("ltree", "ltree", "ltree_send", StringType),
  #("ltree", "lquery", "lquery_send", StringType),
  #("ltree", "ltxtquery", "ltxtq_send", StringType),
  #(
    "hstore",
    "hstore",
    "hstore_send",
    ClientType("dict.Dict(String, Option(String))", "hstore"),
  ),
]

/// The names of the module of the generated types, as the code of a model
/// module writes it before each type and function.
pub const types_alias = "database_types"

/// Returns no type facts.
pub fn empty_types() -> Types {
  new()
}

/// Reads the facts of the types and of the types inside them: elements,
/// base types, subtypes of ranges and fields of composite types.
pub fn load(
  analyzer: Analyzer,
  oids: List(Int),
) -> Result(Types, AnalysisError) {
  let array = "{" <> join(list.map(unique(oids), to_string), ",") <> "}"
  use rows <- try(execute(analyzer, types_sql, [Some(array)]))
  let found = filter_map(rows, decode_row)
  let loaded =
    "{" <> join(list.map(found, fn(entry) { to_string(entry.0) }), ",") <> "}"
  use members <- result.map(execute(analyzer, members_sql, [Some(loaded)]))
  list.map(found, fn(entry) {
    let #(oid, facts) = entry
    let own = filter(members, fn(row) { get_integer(row, 0) == Ok(oid) })
    #(
      oid,
      TypeFacts(
        ..facts,
        labels: filter_map(own, member_of_kind(_, "label"))
          |> list.map(fn(member) { member.0 }),
        fields: filter_map(own, member_of_kind(_, "field")),
      ),
    )
  })
  |> from_list
}

fn member_of_kind(
  row: List(Option(String)),
  kind: String,
) -> Result(#(String, Int), Nil) {
  use found <- try(get_text(row, 1))
  use member <- try(get_text(row, 2))
  use oid <- try(get_integer(row, 3))
  case found == kind {
    True -> Ok(#(member, oid))
    False -> Error(Nil)
  }
}

/// The kinds (`typtype`) of the types that the schema fingerprint of a
/// module names: enum, composite type, range and multirange.
const fingerprint_kinds = ["e", "c", "r", "m"]

/// Returns the enums, composite types, ranges and multiranges that the
/// types of `oids` are or hold, also in an array, a domain, a range or a
/// field of a composite type, each as `quote_ident(schema).quote_ident(name)`,
/// sorted. The types of `pg_catalog` never change, so they are not in the
/// list. These are the `types` of the schema fingerprint of a module.
pub fn fingerprint_types(types: Types, oids: List(Int)) -> List(String) {
  flat_map(oids, fingerprint_type(types, _))
  |> unique
  |> sort(compare)
}

fn fingerprint_type(types: Types, oid: Int) -> List(String) {
  case get(types, oid) {
    Error(Nil) -> []
    Ok(facts) -> {
      let inner =
        [
          facts.element,
          facts.base,
          facts.subtype,
          ..list.map(facts.fields, fn(field) { field.1 })
        ]
        |> flat_map(fingerprint_type(types, _))
      case
        contains(fingerprint_kinds, facts.kind) && facts.schema != "pg_catalog"
      {
        True -> [facts.qualified, ..inner]
        False -> inner
      }
    }
  }
}

/// Returns the name of a domain over a composite type that the type is or
/// holds, also in an array, a range or a field of a composite type.
/// dream_postgres cannot send a value of such a domain: it sends a
/// composite value only with the type of the composite itself.
pub fn composite_domain(types: Types, oid: Int) -> Result(String, Nil) {
  use facts <- try(get(types, oid))
  let base_kind = get(types, facts.base) |> result.map(fn(base) { base.kind })
  case facts.kind, base_kind {
    "d", Ok("c") -> Ok(facts.display_name)
    _, _ ->
      [
        facts.element,
        facts.base,
        facts.subtype,
        ..list.map(facts.fields, fn(field) { field.1 })
      ]
      |> find_map(composite_domain(types, _))
  }
}

/// Returns the Gleam type of a PostgreSQL type, or why it has none.
///
/// PostgreSQL forbids a composite type that holds itself, also through an
/// array or a domain, so the resolution of the fields always ends.
pub fn resolve(types: Types, oid: Int) -> Result(GleamType, Refusal) {
  use facts <- try(
    get(types, oid)
    |> replace_error(Unsupported("the type with oid " <> to_string(oid), "")),
  )
  let is_array = facts.category == "A" && facts.element != 0
  case facts.kind, is_array {
    "d", _ -> resolve(types, facts.base)
    "e", _ -> resolve_enum(facts)
    "c", _ -> resolve_composite(types, facts)
    "r", _ ->
      resolve(types, facts.subtype)
      |> result.map(RangeType)
      |> replace_error(Unsupported(facts.display_name, facts.extension))
    "m", _ ->
      resolve(types, facts.subtype)
      |> result.map(MultirangeType)
      |> replace_error(Unsupported(facts.display_name, facts.extension))
    "p", _ if facts.name == "record" -> Error(AnonymousRecord)
    _, True ->
      resolve(types, facts.element)
      |> result.map(ListType)
      |> result.map_error(fn(refusal) {
        case refusal {
          Unsupported(..) -> Unsupported(facts.display_name, facts.extension)
          other -> other
        }
      })
    _, False -> resolve_base(facts)
  }
}

fn resolve_base(facts: TypeFacts) -> Result(GleamType, Refusal) {
  let name = facts.name
  let in_catalog = facts.schema == "pg_catalog" && facts.extension == ""
  let found = [
    #(in_catalog && contains(integer_names, name), IntType),
    #(in_catalog && contains(float_names, name), FloatType),
    #(in_catalog && name == "numeric", NumericType),
    #(in_catalog && contains(string_names, name), StringType),
    #(in_catalog && name == "bool", BoolType),
    #(in_catalog && name == "bytea", BitArrayType),
    #(in_catalog && name == "timestamp", TimestampType),
    #(in_catalog && name == "timestamptz", TimestampWithTimeZoneType),
    #(in_catalog && name == "date", DateType),
    #(in_catalog && name == "time", TimeOfDayType),
    #(in_catalog && name == "interval", IntervalType),
  ]
  let client =
    list.map(client_types, fn(entry) {
      let #(names, type_text, function) = entry
      #(in_catalog && contains(names, name), ClientType(type_text, function))
    })
  let extension =
    list.map(extension_types, fn(entry) {
      let #(extension, type_name, send, gleam_type) = entry
      #(
        facts.extension == extension && name == type_name && facts.send == send,
        gleam_type,
      )
    })
  find(flatten3(found, client, extension), fn(pair) { pair.0 })
  |> result.map(fn(pair) { pair.1 })
  |> replace_error(Unsupported(facts.display_name, facts.extension))
}

fn flatten3(first: List(a), second: List(a), third: List(a)) -> List(a) {
  list.append(first, list.append(second, third))
}

fn resolve_enum(facts: TypeFacts) -> Result(GleamType, Refusal) {
  use type_name <- try(gleam_type_name(facts))
  use Nil <- try(case facts.labels {
    [] -> Error(NoLabels(facts.display_name))
    _ -> Ok(Nil)
  })
  use variants <- try(
    list.try_map(facts.labels, fn(label) {
      label_variant(label)
      |> result.map(fn(variant) { #(label, variant) })
      |> replace_error(BadLabel(facts.display_name, label))
    }),
  )
  use Nil <- result.map(case first_same(variants) {
    Ok(#(first, second, variant)) ->
      Error(SameVariant(facts.display_name, first, second, variant))
    Error(Nil) -> Ok(Nil)
  })
  EnumType(EnumDefinition(
    sql_name: facts.display_name,
    type_name:,
    labels: facts.labels,
  ))
}

fn resolve_composite(
  types: Types,
  facts: TypeFacts,
) -> Result(GleamType, Refusal) {
  use type_name <- try(gleam_type_name(facts))
  use fields <- try(
    list.try_map(facts.fields, fn(field) {
      let #(field_name, field_oid) = field
      use gleam_name <- try(
        to_value_name(field_name)
        |> result.try(fn(gleam_name) {
          case contains(reserved_field_names, gleam_name) {
            True -> Error(Nil)
            False -> Ok(gleam_name)
          }
        })
        |> replace_error(BadField(facts.display_name, field_name)),
      )
      use field_type <- result.map(
        resolve(types, field_oid)
        |> result.map_error(InField(facts.display_name, field_name, _)),
      )
      #(field_name, #(gleam_name, field_type))
    }),
  )
  let named = list.map(fields, fn(field) { #(field.0, field.1.0) })
  use Nil <- result.map(case first_same(named) {
    Ok(#(first, second, _)) ->
      Error(SameField(facts.display_name, first, second))
    Error(Nil) -> Ok(Nil)
  })
  CompositeType(CompositeDefinition(
    sql_name: facts.display_name,
    type_name:,
    relation: facts.relation,
    fields: list.map(fields, fn(field) { field.1 }),
  ))
}

/// The names that a field of a generated record cannot take, because the
/// generated decoder uses them.
pub const reserved_field_names = ["client", "decode"]

fn gleam_type_name(facts: TypeFacts) -> Result(String, Refusal) {
  to_value_name(facts.name)
  |> result.map(to_type_name)
  |> replace_error(BadTypeName(facts.display_name))
}

/// Returns the Gleam constructor name of an enum label, for example
/// `InProgress` for `in progress`, or `Error(Nil)` when the label gives no
/// Gleam name.
pub fn label_variant(label: String) -> Result(String, Nil) {
  to_value_name(label)
  |> result.map(to_type_name)
}

/// The first two entries with the same second part: the first parts of
/// both, and the second part.
fn first_same(
  entries: List(#(String, String)),
) -> Result(#(String, String, String), Nil) {
  case entries {
    [] -> Error(Nil)
    [#(first, value), ..rest] ->
      case find(rest, fn(other) { other.1 == value }) {
        Ok(#(second, _)) -> Ok(#(first, second, value))
        Error(Nil) -> first_same(rest)
      }
  }
}

/// Returns the text of a refusal, after "the column 'x' " or "the
/// parameter $1 ". `subject` is the column or the placeholder, for the
/// cast that the text suggests, and `is_parameter` tells which way the
/// cast goes.
pub fn refusal_text(
  refusal: Refusal,
  subject: String,
  is_parameter: Bool,
) -> String {
  case refusal {
    Unsupported(name:, extension:) -> {
      let owner = case extension {
        "" -> ""
        _ -> " of the extension " <> extension
      }
      let cast = case is_parameter {
        True ->
          "cast it in the SQL from a supported type, for example "
          <> subject
          <> "::text::"
          <> name
        False ->
          "cast it in the SQL to a supported type, for example "
          <> subject
          <> "::text"
      }
      "has the PostgreSQL type "
      <> name
      <> owner
      <> ", which dream_model does not support; "
      <> cast
    }
    AnonymousRecord ->
      "is an anonymous record (the PostgreSQL type record): it has no field names and no fixed field types, so it has no Gleam type; select each field as its own column, or cast the row to a composite type, for example "
      <> subject
      <> "::my_type"
    BadTypeName(sql_name:) ->
      "has the PostgreSQL type "
      <> sql_name
      <> ", whose name gives no Gleam type name; rename the type in snake case"
    NoLabels(sql_name:) ->
      "has the enum "
      <> sql_name
      <> ", which has no labels, and a Gleam type needs at least one constructor; add a label to the enum"
    BadLabel(sql_name:, label:) ->
      "has the enum "
      <> sql_name
      <> ", whose label '"
      <> label
      <> "' gives no Gleam name; rename the label so that it starts with a letter, for example with ALTER TYPE ... RENAME VALUE"
    SameVariant(sql_name:, first:, second:, variant:) ->
      "has the enum "
      <> sql_name
      <> ", whose labels '"
      <> first
      <> "' and '"
      <> second
      <> "' both give the Gleam name "
      <> variant
      <> "; rename one of the labels"
    BadField(sql_name:, field:) ->
      "has the composite type "
      <> sql_name
      <> ", whose field '"
      <> field
      <> "' gives no Gleam name, or a name that the generated decoder uses (client, decode); rename the field"
    SameField(sql_name:, first:, second:) ->
      "has the composite type "
      <> sql_name
      <> ", whose fields '"
      <> first
      <> "' and '"
      <> second
      <> "' give the same Gleam name; rename one of the fields"
    InField(sql_name:, field:, refusal:) ->
      "has the composite type "
      <> sql_name
      <> ", whose field '"
      <> field
      <> "' "
      <> refusal_text(refusal, subject <> "." <> field, is_parameter)
  }
}

// --- Texts -----------------------------------------------------------------

/// Returns the type of a result as generated code writes it, for example
/// `client.Timestamp` or `List(Option(Int))`.
pub fn type_text(gleam_type: GleamType) -> String {
  type_text_in(gleam_type, types_alias <> ".")
}

/// Returns the type as the module `database_types` itself writes it: its
/// own types with no module.
pub fn local_type_text(gleam_type: GleamType) -> String {
  type_text_in(gleam_type, "")
}

fn type_text_in(gleam_type: GleamType, prefix: String) -> String {
  case gleam_type {
    IntType -> "Int"
    FloatType -> "Float"
    StringType | NumericType -> "String"
    BoolType -> "Bool"
    BitArrayType -> "BitArray"
    TimestampType | TimestampWithTimeZoneType -> "client.Timestamp"
    DateType -> "client.Date"
    TimeOfDayType -> "client.TimeOfDay"
    IntervalType -> "client.Interval"
    ClientType(type_text:, ..) -> type_text
    ListType(element) -> "List(Option(" <> type_text_in(element, prefix) <> "))"
    RangeType(element) ->
      "client.Range(" <> type_text_in(element, prefix) <> ")"
    MultirangeType(element) ->
      "List(client.Range(" <> type_text_in(element, prefix) <> "))"
    EnumType(definition) -> prefix <> definition.type_name
    CompositeType(definition) -> prefix <> definition.type_name
  }
}

/// Returns the type of an array whose elements a `-- not null elements:`
/// hint promised are never NULL, for example `List(String)`.
pub fn promised_list_text(element: GleamType) -> String {
  "List(" <> type_text(element) <> ")"
}

/// Returns the type of a parameter, for example `List(String)`. The
/// elements of an array are an `Option` only with `nullable_elements`.
pub fn parameter_type_text(
  gleam_type: GleamType,
  nullable_elements: Bool,
) -> String {
  case gleam_type, nullable_elements {
    ListType(element), True ->
      "List(Option(" <> parameter_type_text(element, True) <> "))"
    ListType(element), False ->
      "List(" <> parameter_type_text(element, False) <> ")"
    other, _ -> type_text(other)
  }
}

/// Returns True for a `numeric`, also inside an array, a range or a
/// composite type. A query with such a result column needs
/// `client.numeric_as_text`.
pub fn has_numeric(gleam_type: GleamType) -> Bool {
  case gleam_type {
    NumericType -> True
    ListType(element) | RangeType(element) | MultirangeType(element) ->
      has_numeric(element)
    CompositeType(definition) ->
      any(definition.fields, fn(field) { has_numeric(field.1) })
    _ -> False
  }
}

/// Returns the enums and the composite types that a type uses, also
/// inside arrays, ranges and the fields of composite types.
pub fn definitions(gleam_type: GleamType) -> List(Generated) {
  case gleam_type {
    ListType(element) | RangeType(element) | MultirangeType(element) ->
      definitions(element)
    EnumType(definition) -> [GeneratedEnum(definition)]
    CompositeType(definition) -> [
      GeneratedRecord(definition),
      ..flat_map(definition.fields, fn(field) { definitions(field.1) })
    ]
    _ -> []
  }
}

/// Returns the name of the value function and of the decoder of a
/// generated type, for example `membership_role` for `MembershipRole`.
pub fn function_base(type_name: String) -> String {
  to_value_name(type_name) |> result.unwrap("value")
}

/// Returns the decoder of the type for a column, for example
/// `decode.int`. A decoder of a time, a date or an interval fails an
/// infinite value with a message that names the column, which
/// `column_literal` gives as a Gleam string literal.
pub fn decoder_text(gleam_type: GleamType, column_literal: String) -> String {
  decoder_text_in(gleam_type, column_literal, types_alias <> ".")
}

/// Returns the decoder as the module `database_types` itself writes it.
pub fn local_decoder_text(
  gleam_type: GleamType,
  column_literal: String,
) -> String {
  decoder_text_in(gleam_type, column_literal, "")
}

fn decoder_text_in(
  gleam_type: GleamType,
  column_literal: String,
  prefix: String,
) -> String {
  case gleam_type {
    IntType -> "decode.int"
    FloatType -> "decode.float"
    NumericType -> "client.numeric_text_decoder()"
    StringType -> "decode.string"
    BoolType -> "decode.bool"
    BitArrayType -> "decode.bit_array"
    TimestampType ->
      finite(
        "client.finite_timestamp",
        "client.timestamp_decoder()",
        column_literal,
      )
    TimestampWithTimeZoneType ->
      finite(
        "client.finite_timestamp",
        "client.timestamp_with_time_zone_decoder()",
        column_literal,
      )
    DateType ->
      finite(
        "client.finite_date",
        "client.calendar_date_decoder()",
        column_literal,
      )
    TimeOfDayType -> "client.calendar_time_of_day_decoder()"
    IntervalType ->
      finite(
        "client.finite_interval",
        "client.interval_decoder()",
        column_literal,
      )
    ClientType(function:, ..) -> "client." <> function <> "_decoder()"
    ListType(element) ->
      "decode.list(decode.optional("
      <> decoder_text_in(element, column_literal, prefix)
      <> "))"
    RangeType(element) ->
      case finite_bound_decoder(element) {
        Ok(bound) ->
          finite("client.finite_range", range_of(bound), column_literal)
        Error(Nil) -> range_of(decoder_text_in(element, column_literal, prefix))
      }
    MultirangeType(element) ->
      case finite_bound_decoder(element) {
        Ok(bound) ->
          "decode.list("
          <> finite("client.finite_range", range_of(bound), column_literal)
          <> ")"
        Error(Nil) ->
          "client.multirange_decoder("
          <> decoder_text_in(element, column_literal, prefix)
          <> ")"
      }
    EnumType(definition) ->
      prefix <> function_base(definition.type_name) <> "_decoder()"
    CompositeType(definition) ->
      prefix <> function_base(definition.type_name) <> "_decoder()"
  }
}

fn range_of(decoder: String) -> String {
  "client.range_decoder(" <> decoder <> ")"
}

/// The decoder of a bound of a range whose bound can be `infinity` or
/// `-infinity`: a `timestamp`, a `timestamptz` or a `date`. Such a range
/// is read with `client.finite_range`, so that the error names the
/// column. The range decoder fails an infinite bound before it runs the
/// bound decoder, so the bound decoder needs no `client.finite_*`.
fn finite_bound_decoder(element: GleamType) -> Result(String, Nil) {
  case element {
    TimestampType -> Ok("client.timestamp_decoder()")
    TimestampWithTimeZoneType -> Ok("client.timestamp_with_time_zone_decoder()")
    DateType -> Ok("client.calendar_date_decoder()")
    IntType
    | FloatType
    | NumericType
    | StringType
    | BoolType
    | BitArrayType
    | TimeOfDayType
    | IntervalType
    | ClientType(..)
    | ListType(..)
    | RangeType(..)
    | MultirangeType(..)
    | EnumType(..)
    | CompositeType(..) -> Error(Nil)
  }
}

fn finite(wrapper: String, decoder: String, column_literal: String) -> String {
  wrapper <> "(" <> decoder <> ", " <> column_literal <> ")"
}

/// Returns the value function of the type as a function, for example
/// `client.int` or `client.array(client.int, _)`. The elements of an
/// array are sent with `client.nullable` only with `nullable_elements`.
pub fn encoder_text(gleam_type: GleamType, nullable_elements: Bool) -> String {
  encoder_text_in(gleam_type, nullable_elements, types_alias <> ".")
}

/// Returns the value function as the module `database_types` itself
/// writes it: its own functions with no module. The elements of an array
/// in a field of a composite type can be NULL, so `nullable_elements` is
/// True there.
pub fn local_encoder_text(gleam_type: GleamType) -> String {
  encoder_text_in(gleam_type, True, "")
}

fn encoder_text_in(
  gleam_type: GleamType,
  nullable_elements: Bool,
  prefix: String,
) -> String {
  case gleam_type {
    IntType -> "client.int"
    FloatType -> "client.float"
    NumericType -> "client.numeric_text"
    StringType -> "client.text"
    BoolType -> "client.bool"
    BitArrayType -> "client.bytea"
    TimestampType | TimestampWithTimeZoneType -> "client.timestamp"
    DateType -> "client.calendar_date"
    TimeOfDayType -> "client.calendar_time_of_day"
    IntervalType -> "client.interval"
    ClientType(function:, ..) -> "client." <> function
    ListType(element) ->
      "client.array("
      <> element_encoder_text(element, nullable_elements, prefix)
      <> ", _)"
    RangeType(element) ->
      "client.range("
      <> encoder_text_in(element, nullable_elements, prefix)
      <> ", _)"
    MultirangeType(element) ->
      "client.multirange("
      <> encoder_text_in(element, nullable_elements, prefix)
      <> ", _)"
    EnumType(definition) -> prefix <> function_base(definition.type_name)
    CompositeType(definition) -> prefix <> function_base(definition.type_name)
  }
}

/// Returns the call that makes the value of `argument`, for example
/// `client.int(id)`, or `client.nullable(client.int, id)` when the
/// argument is optional.
pub fn encode_call(
  gleam_type: GleamType,
  argument: String,
  optional: Bool,
  nullable_elements: Bool,
) -> String {
  case optional, gleam_type {
    True, _ ->
      "client.nullable("
      <> encoder_text(gleam_type, nullable_elements)
      <> ", "
      <> argument
      <> ")"
    False, ListType(element) ->
      "client.array("
      <> element_encoder_text(element, nullable_elements, types_alias <> ".")
      <> ", "
      <> argument
      <> ")"
    False, RangeType(element) ->
      "client.range("
      <> encoder_text(element, nullable_elements)
      <> ", "
      <> argument
      <> ")"
    False, MultirangeType(element) ->
      "client.multirange("
      <> encoder_text(element, nullable_elements)
      <> ", "
      <> argument
      <> ")"
    False, _ ->
      encoder_text(gleam_type, nullable_elements) <> "(" <> argument <> ")"
  }
}

/// The value function of an array element, which can be NULL only with
/// `nullable_elements`.
fn element_encoder_text(
  element: GleamType,
  nullable_elements: Bool,
  prefix: String,
) -> String {
  case nullable_elements {
    True ->
      "client.nullable("
      <> encoder_text_in(element, nullable_elements, prefix)
      <> ", _)"
    False -> encoder_text_in(element, nullable_elements, prefix)
  }
}

fn decode_row(row: List(Option(String))) -> Result(#(Int, TypeFacts), Nil) {
  use oid <- try(get_integer(row, 0))
  use name <- try(get_text(row, 1))
  use schema <- try(get_text(row, 2))
  use kind <- try(get_text(row, 3))
  use category <- try(get_text(row, 4))
  use element <- try(get_integer(row, 5))
  use base <- try(get_integer(row, 6))
  use display_name <- try(get_text(row, 7))
  use extension <- try(get_text(row, 8))
  use send <- try(get_text(row, 9))
  use subtype <- try(get_integer(row, 10))
  use relation <- try(get_text(row, 11))
  use qualified <- result.map(get_text(row, 12))
  #(
    oid,
    TypeFacts(
      name:,
      schema:,
      kind:,
      category:,
      element:,
      base:,
      display_name:,
      extension:,
      send:,
      subtype:,
      relation:,
      qualified:,
      labels: [],
      fields: [],
    ),
  )
}

fn get_text(row: List(Option(String)), index: Int) -> Result(String, Nil) {
  drop(row, index)
  |> first
  |> try(to_result(_, Nil))
}

fn get_integer(row: List(Option(String)), index: Int) -> Result(Int, Nil) {
  get_text(row, index)
  |> try(parse)
}
