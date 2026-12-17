//// The Gleam type of each PostgreSQL type that generated code supports,
//// with the codec that reads and writes it.
////
//// The types come from `codec.standard_codecs` of dream_postgres: the
//// generator looks the name of a base type up in that list, and writes the
//// codec, the Gleam type and the imports that the mapping gives. A type
//// that dream_postgres adds to the list works here with no change. A type
//// with two codecs, such as `date`, gets the first one, which refuses
//// `infinity` with an error that names the column.
////
//// Around these, the generator writes:
////
//// | PostgreSQL | Gleam | Codec |
//// | --- | --- | --- |
//// | a range | `Range(T)` of its subtype | `range(codec)` |
//// | a multirange | `List(Range(T))` of its subtype | `multirange(codec)` |
//// | an enum | a generated custom type in the module `database_types` | its generated codec |
//// | a composite type | a generated record in the module `database_types`, each field an `Option` | its generated codec |
//// | an array of a supported type | `List(Option(T))` for a result, `List(T)` for a parameter | `array(nullable(codec))`, `array(codec)` |
////
//// A domain has the type of its base type. Every other type is refused,
//// with the reason.
////
//// PostgreSQL never forbids a NULL element in an array, so each element of
//// a result `List` is an `Option`, unless a `-- not null elements:` hint
//// promised that the elements are never NULL. A parameter comes from the
//// app, so its elements are not `Option`, unless a `-- nullable
//// elements:` hint asks for it.

import dream_model/generator/name.{to_type_name, to_value_name}
import dream_model/nullability.{
  type AnalysisError, type Analyzer, DatabaseFailed, catalog_connection,
}
import dream_postgres/codec.{type CodecMapping, array, standard_codecs}
import dream_postgres/query.{all, named, parameter, query}
import dream_postgres/row.{type Row, column, row}
import gleam/dict.{type Dict, from_list, get, new}
import gleam/int.{to_string}
import gleam/list.{contains, filter, filter_map, find, flat_map, sort, unique}
import gleam/result.{map_error, replace_error, try}
import gleam/string.{compare}

/// A Gleam type of a column or a parameter.
pub type GleamType {
  /// A type that a standard codec of dream_postgres reads, as its mapping
  /// in `codec.standard_codecs` describes it.
  StandardType(mapping: CodecMapping)
  ListType(element: GleamType)
  /// A range of the subtype `element`: `Range(T)`.
  RangeType(element: GleamType)
  /// A multirange of the subtype `element`: `List(Range(T))`.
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
    /// The name of the type with no schema, for example `mood`, as the
    /// codec names it.
    name: String,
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
    /// The name of the type with no schema, for example `address`, as the
    /// codec names it.
    name: String,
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
  /// A field of a composite type that gives no Gleam name.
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
  "select e.enumtypid, 'label'::pg_catalog.text, e.enumlabel::pg_catalog.text,
  0::pg_catalog.oid, e.enumsortorder::pg_catalog.float8 as position
from pg_catalog.pg_enum e
where e.enumtypid = any($1::pg_catalog.oid[])
union all
select t.oid, 'field'::pg_catalog.text, a.attname::pg_catalog.text,
  a.atttypid, a.attnum::pg_catalog.float8
from pg_catalog.pg_type t
join pg_catalog.pg_attribute a on a.attrelid = t.typrelid
where t.oid = any($1::pg_catalog.oid[]) and t.typtype = 'c'
  and a.attnum > 0 and not a.attisdropped
order by 1, 5"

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
  let connection = catalog_connection(analyzer)
  use found <- try(
    query(types_sql)
    |> named("dream_model.types")
    |> parameter(array(codec.int), unique(oids))
    |> all(type_row(), connection)
    |> map_error(DatabaseFailed),
  )
  use members <- result.map(
    query(members_sql)
    |> named("dream_model.type_members")
    |> parameter(array(codec.int), list.map(found, type_oid))
    |> all(member_row(), connection)
    |> map_error(DatabaseFailed),
  )
  list.map(found, with_members(_, members))
  |> from_list
}

/// A label of an enum or a field of a composite type: the oid of its type,
/// `label` or `field`, its name, and the type of a field.
type Member {
  Member(type_oid: Int, kind: String, name: String, member_type: Int)
}

fn type_oid(entry: #(Int, TypeFacts)) -> Int {
  entry.0
}

fn with_members(
  entry: #(Int, TypeFacts),
  members: List(Member),
) -> #(Int, TypeFacts) {
  let #(oid, facts) = entry
  let own = filter(members, fn(member) { member.type_oid == oid })
  #(
    oid,
    TypeFacts(
      ..facts,
      labels: filter_map(own, member_of_kind(_, "label"))
        |> list.map(fn(member) { member.0 }),
      fields: filter_map(own, member_of_kind(_, "field")),
    ),
  )
}

fn member_of_kind(member: Member, kind: String) -> Result(#(String, Int), Nil) {
  case member.kind == kind {
    True -> Ok(#(member.name, member.member_type))
    False -> Error(Nil)
  }
}

fn member_row() -> Row(Member) {
  use type_oid <- column(codec.int)
  use kind <- column(codec.text)
  use name <- column(codec.text)
  use member_type <- column(codec.int)
  use _position <- column(codec.float)
  row(Member(type_oid:, kind:, name:, member_type:))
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

// A base type has the first standard codec that accepts its name, as the
// codecs of dream_postgres accept a type by its name. Only a type of
// PostgreSQL itself or of an extension counts: another type with such a
// name, for example a `citext` that a schema of the application defines,
// is not the type that the codec reads.
fn resolve_base(facts: TypeFacts) -> Result(GleamType, Refusal) {
  let is_known = facts.schema == "pg_catalog" || facts.extension != ""
  find(standard_codecs(), fn(mapping) {
    is_known && contains(mapping.postgres_types, facts.name)
  })
  |> result.map(StandardType)
  |> replace_error(Unsupported(facts.display_name, facts.extension))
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
    name: facts.name,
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
    name: facts.name,
    type_name:,
    relation: facts.relation,
    fields: list.map(fields, fn(field) { field.1 }),
  ))
}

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
      <> "' gives no Gleam name; rename the field"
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

/// The alias of the module `dream_postgres/codec` in the code that the
/// generator writes before `unqualified.unqualify` removes it.
pub const codec_alias = "codec"

const range_path = "dream_postgres/range"

/// Returns the modules that the types and the codecs of the standard
/// mappings come from, each with its alias: the last part of its path.
/// `gleam/option` is not in the list, because a generated module imports
/// `Option` on its own.
pub fn standard_modules() -> List(#(String, String)) {
  flat_map(standard_codecs(), fn(mapping) { mapping.imports })
  |> list.map(import_path)
  |> list.append([range_path])
  |> filter(fn(path) { path != option_path })
  |> unique
  |> sort(compare)
  |> list.map(fn(path) { #(path, path_alias(path)) })
}

const option_path = "gleam/option"

// `dream_postgres/time.{type Interval}` gives `dream_postgres/time`.
fn import_path(line: String) -> String {
  string.split(line, ".{") |> list.first |> result.unwrap(line)
}

fn path_alias(path: String) -> String {
  string.split(path, "/") |> list.last |> result.unwrap(path)
}

// The types that the import lines of a mapping name, each with the alias
// of its module: `#("Interval", "time")`.
fn imported_types(mapping: CodecMapping) -> List(#(String, String)) {
  flat_map(mapping.imports, fn(line) {
    case string.split_once(line, ".{") {
      Ok(#(path, names)) if path != option_path ->
        string.replace(names, "}", "")
        |> string.split(",")
        |> filter_map(fn(item) {
          case string.trim(item) {
            "type " <> type_name -> Ok(#(type_name, path_alias(path)))
            _ -> Error(Nil)
          }
        })
      _ -> []
    }
  })
}

// The Gleam type of a mapping with the module before each imported type,
// for example `time.MaybeInfinite(calendar.Date)`.
fn standard_type_text(mapping: CodecMapping) -> String {
  let types = imported_types(mapping)
  type_words(string.to_graphemes(mapping.gleam_type), "", [])
  |> list.map(fn(word) {
    case list.key_find(types, word) {
      Ok(alias) -> alias <> "." <> word
      Error(Nil) -> word
    }
  })
  |> string.concat
}

const word_characters =
  "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_"

// Splits a type into its names and the signs between them.
fn type_words(
  characters: List(String),
  word: String,
  words: List(String),
) -> List(String) {
  case characters {
    [] -> list.reverse([word, ..words])
    [character, ..rest] ->
      case string.contains(word_characters, character) {
        True -> type_words(rest, word <> character, words)
        False -> type_words(rest, "", [character, word, ..words])
      }
  }
}

/// Returns the type of a result as generated code writes it, for example
/// `timestamp.Timestamp` or `List(Option(Int))`.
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
    StandardType(mapping) -> standard_type_text(mapping)
    ListType(element) -> "List(Option(" <> type_text_in(element, prefix) <> "))"
    RangeType(element) -> "range.Range(" <> type_text_in(element, prefix) <> ")"
    MultirangeType(element) ->
      "List(range.Range(" <> type_text_in(element, prefix) <> "))"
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
    StandardType(..) -> []
  }
}

/// Returns the start of the name of the codec function of a generated
/// type, for example `membership_role` for `MembershipRole`, whose codec
/// is `membership_role_codec`.
pub fn function_base(type_name: String) -> String {
  to_value_name(type_name) |> result.unwrap("value")
}

/// The end of the name of the codec function of each generated type.
pub const codec_suffix = "_codec"

/// Returns the codec that reads a result column of the type, for example
/// `codec.int` or `codec.array(codec.nullable(codec.text))`. The elements
/// of an array can be NULL.
pub fn codec_text(gleam_type: GleamType) -> String {
  codec_text_in(gleam_type, True, types_alias <> ".")
}

/// Returns the codec of an array whose elements a `-- not null elements:`
/// hint promised are never NULL, for example `codec.array(codec.text)`. A
/// NULL element gives an error that names the column.
pub fn promised_codec_text(element: GleamType) -> String {
  codec_alias <> ".array(" <> codec_text(element) <> ")"
}

/// Returns the codec that writes a parameter of the type. The elements of
/// an array can be NULL only with `nullable_elements`.
pub fn parameter_codec_text(
  gleam_type: GleamType,
  nullable_elements: Bool,
) -> String {
  codec_text_in(gleam_type, nullable_elements, types_alias <> ".")
}

/// Returns the codec as the module `database_types` itself writes it: its
/// own codecs with no module. The elements of an array in a field of a
/// composite type can be NULL.
pub fn local_codec_text(gleam_type: GleamType) -> String {
  codec_text_in(gleam_type, True, "")
}

fn codec_text_in(
  gleam_type: GleamType,
  nullable_elements: Bool,
  prefix: String,
) -> String {
  case gleam_type {
    StandardType(mapping) -> codec_alias <> "." <> mapping.code
    ListType(element) ->
      codec_alias
      <> ".array("
      <> element_codec_text(element, nullable_elements, prefix)
      <> ")"
    RangeType(element) ->
      codec_alias
      <> ".range("
      <> codec_text_in(element, nullable_elements, prefix)
      <> ")"
    MultirangeType(element) ->
      codec_alias
      <> ".multirange("
      <> codec_text_in(element, nullable_elements, prefix)
      <> ")"
    EnumType(definition) ->
      prefix <> function_base(definition.type_name) <> codec_suffix <> "()"
    CompositeType(definition) ->
      prefix <> function_base(definition.type_name) <> codec_suffix <> "()"
  }
}

// The codec of an array element, which can be NULL only with
// `nullable_elements`.
fn element_codec_text(
  element: GleamType,
  nullable_elements: Bool,
  prefix: String,
) -> String {
  let inner = codec_text_in(element, nullable_elements, prefix)
  case nullable_elements {
    True -> codec_alias <> ".nullable(" <> inner <> ")"
    False -> inner
  }
}

/// Returns the codec with `codec.nullable` around it when `optional`.
pub fn optional_codec_text(codec: String, optional: Bool) -> String {
  case optional {
    True -> codec_alias <> ".nullable(" <> codec <> ")"
    False -> codec
  }
}

fn type_row() -> Row(#(Int, TypeFacts)) {
  use oid <- column(codec.int)
  use name <- column(codec.text)
  use schema <- column(codec.text)
  use kind <- column(codec.text)
  use category <- column(codec.text)
  use element <- column(codec.int)
  use base <- column(codec.int)
  use display_name <- column(codec.text)
  use extension <- column(codec.text)
  use send <- column(codec.text)
  use subtype <- column(codec.int)
  use relation <- column(codec.text)
  use qualified <- column(codec.text)
  row(#(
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
  ))
}
