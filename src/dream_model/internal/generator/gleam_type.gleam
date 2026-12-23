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

import dream_model/internal/analysis/nullability.{
  type AnalysisError, type Analyzer, DatabaseFailed, catalog_connection,
}
import dream_model/internal/generator/name.{format_type_name, format_value_name}
import dream_postgres/codec.{type CodecMapping, array, standard_codecs}
import dream_postgres/query.{all, named, parameter, query}
import dream_postgres/row.{type Row, column, row}
import gleam/dict.{type Dict, from_list, get}
import gleam/int.{to_string}
import gleam/list.{
  append, contains, filter, filter_map, find, flat_map, key_find, last, reverse,
  sort, try_map, unique,
}
import gleam/result.{map_error, replace_error, try, unwrap}
import gleam/string.{
  compare, concat, replace, split, split_once, to_graphemes, trim,
}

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

/// A label of an enum or a field of a composite type: the oid of its type,
/// `label` or `field`, its name, and the type of a field.
type Member {
  Member(type_oid: Int, kind: String, name: String, member_type: Int)
}

/// The kinds (`typtype`) of the types that the schema fingerprint of a
/// module names: enum, composite type, range and multirange.
const fingerprint_kinds = ["e", "c", "r", "m"]

// --- Texts -----------------------------------------------------------------

/// The alias of the module `dream_postgres/codec` in the code that the
/// generator writes before `unqualified.unqualify` removes it.
pub const codec_alias = "codec"

const range_path = "dream_postgres/range"

const option_path = "gleam/option"

const word_characters =
  "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_"

/// The end of the name of the codec function of each generated type.
pub const codec_suffix = "_codec"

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
    |> parameter(array(codec.int), list.map(found, get_type_oid))
    |> all(member_row(), connection)
    |> map_error(DatabaseFailed),
  )
  list.map(found, add_members(_, members))
  |> from_list
}

/// Returns the enums, composite types, ranges and multiranges that the
/// types of `oids` are or hold, also in an array, a domain, a range or a
/// field of a composite type, each as `quote_ident(schema).quote_ident(name)`,
/// sorted. The types of `pg_catalog` never change, so they are not in the
/// list. These are the `types` of the schema fingerprint of a module.
pub fn get_fingerprint_types(types: Types, oids: List(Int)) -> List(String) {
  flat_map(oids, get_fingerprint_type(types, _))
  |> unique
  |> sort(compare)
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
  find_type_kind(facts, is_array, types)
}

/// Returns the Gleam constructor name of an enum label, for example
/// `InProgress` for `in progress`, or `Error(Nil)` when the label gives no
/// Gleam name.
pub fn get_label_variant(label: String) -> Result(String, Nil) {
  format_value_name(label)
  |> result.map(format_type_name)
}

/// Returns the text of a refusal, after "the column 'x' " or "the
/// parameter $1 ". `subject` is the column or the placeholder, for the
/// cast that the text suggests, and `is_parameter` tells which way the
/// cast goes.
pub fn format_refusal_text(
  refusal: Refusal,
  subject: String,
  is_parameter: Bool,
) -> String {
  format_unsupported_type(refusal, is_parameter, subject)
}

/// Returns the modules that the types and the codecs of the standard
/// mappings come from, each with its alias: the last part of its path.
/// `gleam/option` is not in the list, because a generated module imports
/// `Option` on its own.
pub fn standard_modules() -> List(#(String, String)) {
  flat_map(standard_codecs(), get_codec_imports)
  |> list.map(get_import_path)
  |> append([range_path])
  |> filter(is_codec_import)
  |> unique
  |> sort(compare)
  |> list.map(get_path_entry)
}

/// Returns the type of a result as generated code writes it, for example
/// `timestamp.Timestamp` or `List(Option(Int))`.
pub fn format_type_text(gleam_type: GleamType) -> String {
  format_type_in(gleam_type, types_alias <> ".")
}

/// Returns the type as the module `database_types` itself writes it: its
/// own types with no module.
pub fn format_local_type_text(gleam_type: GleamType) -> String {
  format_type_in(gleam_type, "")
}

/// Returns the type of an array whose elements a `-- not null elements:`
/// hint promised are never NULL, for example `List(String)`.
pub fn format_promised_list_text(element: GleamType) -> String {
  "List(" <> format_type_text(element) <> ")"
}

/// Returns the type of a parameter, for example `List(String)`. The
/// elements of an array are an `Option` only with `nullable_elements`.
pub fn format_parameter_type_text(
  gleam_type: GleamType,
  nullable_elements: Bool,
) -> String {
  case gleam_type, nullable_elements {
    ListType(element), True ->
      "List(Option(" <> format_parameter_type_text(element, True) <> "))"
    ListType(element), False ->
      "List(" <> format_parameter_type_text(element, False) <> ")"
    other, _ -> format_type_text(other)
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
      ..flat_map(definition.fields, get_field_definitions)
    ]
    StandardType(..) -> []
  }
}

/// Returns the start of the name of the codec function of a generated
/// type, for example `membership_role` for `MembershipRole`, whose codec
/// is `membership_role_codec`.
pub fn get_function_base(type_name: String) -> String {
  format_value_name(type_name) |> unwrap("value")
}

/// Returns the codec that reads a result column of the type, for example
/// `codec.int` or `codec.array(codec.nullable(codec.text))`. The elements
/// of an array can be NULL.
pub fn format_codec_text(gleam_type: GleamType) -> String {
  format_codec_in(gleam_type, True, types_alias <> ".")
}

/// Returns the codec of an array whose elements a `-- not null elements:`
/// hint promised are never NULL, for example `codec.array(codec.text)`. A
/// NULL element gives an error that names the column.
pub fn format_promised_codec_text(element: GleamType) -> String {
  codec_alias <> ".array(" <> format_codec_text(element) <> ")"
}

/// Returns the codec that writes a parameter of the type. The elements of
/// an array can be NULL only with `nullable_elements`.
pub fn format_parameter_codec_text(
  gleam_type: GleamType,
  nullable_elements: Bool,
) -> String {
  format_codec_in(gleam_type, nullable_elements, types_alias <> ".")
}

/// Returns the codec as the module `database_types` itself writes it: its
/// own codecs with no module. The elements of an array in a field of a
/// composite type can be NULL.
pub fn format_local_codec_text(gleam_type: GleamType) -> String {
  format_codec_in(gleam_type, True, "")
}

/// Returns the codec with `codec.nullable` around it when `optional`.
pub fn format_optional_codec_text(codec: String, optional: Bool) -> String {
  case optional {
    True -> codec_alias <> ".nullable(" <> codec <> ")"
    False -> codec
  }
}

fn get_type_oid(entry: #(Int, TypeFacts)) -> Int {
  entry.0
}

fn add_members(
  entry: #(Int, TypeFacts),
  members: List(Member),
) -> #(Int, TypeFacts) {
  let #(oid, facts) = entry
  let own = filter(members, has_member_type(_, oid))
  #(
    oid,
    TypeFacts(
      ..facts,
      labels: filter_map(own, find_member_by_kind(_, "label"))
        |> list.map(get_member_name),
      fields: filter_map(own, find_member_by_kind(_, "field")),
    ),
  )
}

fn find_member_by_kind(
  member: Member,
  kind: String,
) -> Result(#(String, Int), Nil) {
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

fn get_fingerprint_type(types: Types, oid: Int) -> List(String) {
  get_fingerprint_components(types, oid)
}

// A base type has the first standard codec that accepts its name, as the
// codecs of dream_postgres accept a type by its name. Only a type of
// PostgreSQL itself or of an extension counts: another type with such a
// name, for example a `citext` that a schema of the application defines,
// is not the type that the codec reads.
fn find_base(facts: TypeFacts) -> Result(GleamType, Refusal) {
  let is_known = facts.schema == "pg_catalog" || facts.extension != ""
  find(standard_codecs(), is_mapping_for_type(_, is_known, facts))
  |> result.map(StandardType)
  |> replace_error(Unsupported(facts.display_name, facts.extension))
}

fn find_enum(facts: TypeFacts) -> Result(GleamType, Refusal) {
  use type_name <- try(get_gleam_type_name(facts))
  use Nil <- try(parse_enum(facts))
  use variants <- try(try_map(facts.labels, create_variant(_, facts)))
  use Nil <- result.map(case find_first_match(variants) {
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

fn find_composite(
  types: Types,
  facts: TypeFacts,
) -> Result(GleamType, Refusal) {
  use type_name <- try(get_gleam_type_name(facts))
  use fields <- try(
    try_map(facts.fields, find_composite_field(_, facts, types)),
  )
  let named = list.map(fields, get_field_pair)
  use Nil <- result.map(case find_first_match(named) {
    Ok(#(first, second, _)) ->
      Error(SameField(facts.display_name, first, second))
    Error(Nil) -> Ok(Nil)
  })
  CompositeType(CompositeDefinition(
    sql_name: facts.display_name,
    name: facts.name,
    type_name:,
    relation: facts.relation,
    fields: list.map(fields, get_field_types),
  ))
}

fn get_gleam_type_name(facts: TypeFacts) -> Result(String, Refusal) {
  format_value_name(facts.name)
  |> result.map(format_type_name)
  |> replace_error(BadTypeName(facts.display_name))
}

/// The first two entries with the same second part: the first parts of
/// both, and the second part.
fn find_first_match(
  entries: List(#(String, String)),
) -> Result(#(String, String, String), Nil) {
  find_duplicate_entry(entries)
}

// `dream_postgres/time.{type Interval}` gives `dream_postgres/time`.
fn get_import_path(line: String) -> String {
  split(line, ".{") |> list.first |> unwrap(line)
}

fn get_path_alias(path: String) -> String {
  split(path, "/") |> last |> unwrap(path)
}

// The types that the import lines of a mapping name, each with the alias
// of its module: `#("Interval", "time")`.
fn get_imported_types(mapping: CodecMapping) -> List(#(String, String)) {
  flat_map(mapping.imports, parse_type_import)
}

// The Gleam type of a mapping with the module before each imported type,
// for example `time.MaybeInfinite(calendar.Date)`.
fn format_standard_type_text(mapping: CodecMapping) -> String {
  let types = get_imported_types(mapping)
  get_type_words(to_graphemes(mapping.gleam_type), "", [])
  |> list.map(format_type_word(_, types))
  |> concat
}

// Splits a type into its names and the signs between them.
fn get_type_words(
  characters: List(String),
  word: String,
  words: List(String),
) -> List(String) {
  parse_word_parts(characters, word, words)
}

fn format_type_in(gleam_type: GleamType, prefix: String) -> String {
  case gleam_type {
    StandardType(mapping) -> format_standard_type_text(mapping)
    ListType(element) ->
      "List(Option(" <> format_type_in(element, prefix) <> "))"
    RangeType(element) ->
      "range.Range(" <> format_type_in(element, prefix) <> ")"
    MultirangeType(element) ->
      "List(range.Range(" <> format_type_in(element, prefix) <> "))"
    EnumType(definition) -> prefix <> definition.type_name
    CompositeType(definition) -> prefix <> definition.type_name
  }
}

fn format_codec_in(
  gleam_type: GleamType,
  nullable_elements: Bool,
  prefix: String,
) -> String {
  case gleam_type {
    StandardType(mapping) -> codec_alias <> "." <> mapping.code
    ListType(element) ->
      codec_alias
      <> ".array("
      <> format_element_codec_text(element, nullable_elements, prefix)
      <> ")"
    RangeType(element) ->
      codec_alias
      <> ".range("
      <> format_codec_in(element, nullable_elements, prefix)
      <> ")"
    MultirangeType(element) ->
      codec_alias
      <> ".multirange("
      <> format_codec_in(element, nullable_elements, prefix)
      <> ")"
    EnumType(definition) ->
      prefix <> get_function_base(definition.type_name) <> codec_suffix <> "()"
    CompositeType(definition) ->
      prefix <> get_function_base(definition.type_name) <> codec_suffix <> "()"
  }
}

// The codec of an array element, which can be NULL only with
// `nullable_elements`.
fn format_element_codec_text(
  element: GleamType,
  nullable_elements: Bool,
  prefix: String,
) -> String {
  let inner = format_codec_in(element, nullable_elements, prefix)
  case nullable_elements {
    True -> codec_alias <> ".nullable(" <> inner <> ")"
    False -> inner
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

fn add_type_context(refusal, facts: TypeFacts) {
  case refusal {
    Unsupported(..) -> Unsupported(facts.display_name, facts.extension)
    other -> other
  }
}

fn get_codec_imports(mapping: CodecMapping) {
  mapping.imports
}

fn is_codec_import(path) -> Bool {
  path != option_path
}

fn get_path_entry(path) {
  #(path, get_path_alias(path))
}

fn has_member_type(member: Member, oid) -> Bool {
  member.type_oid == oid
}

fn get_member_name(member: #(String, Int)) {
  member.0
}

fn get_field_type(field: #(String, Int)) {
  field.1
}

fn is_mapping_for_type(
  mapping: CodecMapping,
  is_known,
  facts: TypeFacts,
) -> Bool {
  is_known && contains(mapping.postgres_types, facts.name)
}

fn add_variant_name(variant, label) {
  #(label, variant)
}

fn create_variant(label, facts: TypeFacts) {
  get_label_variant(label)
  |> result.map(add_variant_name(_, label))
  |> replace_error(BadLabel(facts.display_name, label))
}

fn find_composite_field(field: #(String, Int), facts: TypeFacts, types) {
  let #(field_name, field_oid) = field
  use gleam_name <- try(
    format_value_name(field_name)
    |> replace_error(BadField(facts.display_name, field_name)),
  )
  use field_type <- result.map(
    resolve(types, field_oid)
    |> result.map_error(InField(facts.display_name, field_name, _)),
  )
  #(field_name, #(gleam_name, field_type))
}

fn get_field_pair(field: #(String, #(String, GleamType))) {
  #(field.0, field.1.0)
}

fn get_field_types(field: #(String, #(String, GleamType))) {
  field.1
}

fn has_same_value(other: #(String, String), value) -> Bool {
  other.1 == value
}

fn parse_imported_type(item, path) {
  case trim(item) {
    "type " <> type_name -> Ok(#(type_name, get_path_alias(path)))
    _ -> Error(Nil)
  }
}

fn parse_type_import(line) {
  case split_once(line, ".{") {
    Ok(#(path, names)) if path != option_path ->
      replace(names, "}", "")
      |> split(",")
      |> filter_map(parse_imported_type(_, path))
    Ok(_) | Error(Nil) -> []
  }
}

fn format_type_word(word, types) {
  case key_find(types, word) {
    Ok(alias) -> alias <> "." <> word
    Error(Nil) -> word
  }
}

fn find_type_kind(
  facts: TypeFacts,
  is_array: Bool,
  types: Dict(Int, TypeFacts),
) -> Result(GleamType, Refusal) {
  case facts.kind, is_array {
    "d", _ -> resolve(types, facts.base)
    "e", _ -> find_enum(facts)
    "c", _ -> find_composite(types, facts)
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
      |> result.map_error(add_type_context(_, facts))
    _, False -> find_base(facts)
  }
}

fn format_unsupported_type(
  refusal: Refusal,
  is_parameter: Bool,
  subject: String,
) -> String {
  case refusal {
    Unsupported(name:, extension:) ->
      format_cast_message(name, extension, is_parameter, subject)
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
      <> format_refusal_text(refusal, subject <> "." <> field, is_parameter)
  }
}

fn format_extension(extension) -> String {
  case extension {
    "" -> ""
    _ -> " of the extension " <> extension
  }
}

fn format_cast_advice(is_parameter: Bool, subject: String, name) -> String {
  case is_parameter {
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
}

fn get_fingerprint_components(
  types: Dict(Int, TypeFacts),
  oid: Int,
) -> List(String) {
  case get(types, oid) {
    Error(Nil) -> []
    Ok(facts) -> {
      let inner =
        [
          facts.element,
          facts.base,
          facts.subtype,
          ..list.map(facts.fields, get_field_type)
        ]
        |> flat_map(get_fingerprint_type(types, _))
      get_kind_fingerprint(facts, inner)
    }
  }
}

fn get_kind_fingerprint(facts: TypeFacts, inner: List(String)) -> List(String) {
  case has_user_fingerprint(facts) {
    True -> [facts.qualified, ..inner]
    False -> inner
  }
}

fn parse_enum(facts: TypeFacts) -> Result(Nil, Refusal) {
  case facts.labels {
    [] -> Error(NoLabels(facts.display_name))
    _ -> Ok(Nil)
  }
}

fn find_duplicate_entry(
  entries: List(#(String, String)),
) -> Result(#(String, String, String), Nil) {
  case entries {
    [] -> Error(Nil)
    [#(first, value), ..rest] -> compare_entry(rest, value, first)
  }
}

fn compare_entry(
  rest: List(#(String, String)),
  value: String,
  first: String,
) -> Result(#(String, String, String), Nil) {
  case find(rest, has_same_value(_, value)) {
    Ok(#(second, _)) -> Ok(#(first, second, value))
    Error(Nil) -> find_first_match(rest)
  }
}

fn parse_word_parts(
  characters: List(String),
  word: String,
  words: List(String),
) -> List(String) {
  case characters {
    [] -> reverse([word, ..words])
    [character, ..rest] -> parse_word_character(character, rest, word, words)
  }
}

fn parse_word_character(
  character: String,
  rest: List(String),
  word: String,
  words: List(String),
) -> List(String) {
  case string.contains(word_characters, character) {
    True -> get_type_words(rest, word <> character, words)
    False -> get_type_words(rest, "", [character, word, ..words])
  }
}

fn format_cast_message(
  name,
  extension,
  is_parameter: Bool,
  subject: String,
) -> String {
  let owner = format_extension(extension)
  let cast = format_cast_advice(is_parameter, subject, name)
  "has the PostgreSQL type "
  <> name
  <> owner
  <> ", which dream_model does not support; "
  <> cast
}

fn has_user_fingerprint(facts: TypeFacts) -> Bool {
  contains(fingerprint_kinds, facts.kind) && facts.schema != "pg_catalog"
}

fn get_field_definitions(field: #(String, GleamType)) {
  definitions(field.1)
}
