//// Writes the Gleam module of one model folder from the descriptions of its
//// SQL files, and checks the record types across every model.
////
//// The text that `render` returns is valid Gleam. The command formats it
//// with `gleam format` before it writes it.

import dream_model/internal/generator/example.{format_example}
import dream_model/internal/generator/gleam_type.{
  ListType, codec_alias, format_codec_text, format_optional_codec_text,
  format_parameter_codec_text, format_parameter_type_text,
  format_promised_codec_text, format_promised_list_text, format_type_text,
  standard_modules, types_alias,
}
import dream_model/internal/generator/name.{format_type_name, format_value_name}
import dream_model/internal/generator/query.{
  type Argument, type Field, type Model, type Problem, type Query, NoOutput,
  Problem, RecordOutput, ValueOutput, get_argument_name, get_query_relations,
  problem_to_string,
}
import dream_model/internal/generator/query_hint.{
  type Returns, type TypeName, LocalType, ModuleType, ReturnsMany, ReturnsMaybe,
  ReturnsNone, ReturnsOne,
}
import dream_model/internal/generator/unqualified.{
  type Import, Import, format_module_import, unqualify,
}
import gleam/dict
import gleam/list.{
  any, contains, count, drop, filter, filter_map, find, flat_map, flatten, fold,
  index_map, key_find, length, reverse, sort, take, unique,
}
import gleam/option.{type Option, None, Some, from_result}
import gleam/result.{try, unwrap}
import gleam/string.{compare, concat, join, replace, split, starts_with}

/// The SQL files of one model folder, described.
pub type Unit {
  Unit(
    model: Model,
    /// The folder of the SQL files, for example `src/app/models/user`.
    folder: String,
    /// Sorted by file name.
    queries: List(Query),
  )
}

/// A record type that a SQL file returns.
type Definition {
  Definition(
    module: String,
    name: String,
    file: String,
    line: Int,
    fields: List(Field),
  )
}

/// A record type that a generated module decodes.
type Record {
  Record(
    /// `None` for a type of the module itself, else the alias of the
    /// module of the type.
    alias: Option(String),
    name: String,
    fields: List(Field),
    /// The first file of the model that returns the type.
    file: String,
    /// The line of the returns hint of that file, or of its statement.
    line: Int,
  )
}

/// A unique constraint that a `-- unique:` hint of the model names. It
/// gives one constructor of the constraint type of the module.
type Constraint {
  Constraint(
    /// The name of the constraint in the database, for example
    /// `users_email_key`.
    name: String,
    /// The constructor, for example `UsersEmailKey`, or `Error(Nil)` when
    /// the name gives no Gleam name.
    constructor: Result(String, Nil),
    /// The first file of the model that names the constraint.
    file: String,
  )
}

/// The names that a generated module gives to its own values, besides the
/// functions of its SQL files and its row readers.
pub const own_names = ["queries", "schema_fingerprint", "violated"]

/// The end of the name of each row reader of a generated module.
const reader_suffix = "_row"

/// The modules of dream_postgres and dream_errors that a generated module
/// can import, besides the modules of the standard codecs: the path and
/// the alias of each.
const api_modules = [
  #("dream_errors", "dream_errors"),
  #("dream_postgres/boot_check", "boot_check"),
  #("dream_postgres/codec", "codec"),
  #("dream_postgres/error", "error"),
  #("dream_postgres/pool", "pool"),
  #("dream_postgres/query", "query"),
  #("dream_postgres/row", "row"),
]

/// The type and constructor names that a type of the module itself cannot
/// take: the types and constructors of the Gleam prelude, and the names
/// that the module imports without a module (`Option`, `Some`, `None`). A
/// record type gives a constructor of its own name, so each of them would
/// shadow one that the module uses.
pub const reserved_type_names = [
  "BitArray", "Bool", "Error", "False", "Float", "Int", "List", "Nil", "None",
  "Ok", "Option", "Result", "Some", "String", "True", "UtfCodepoint",
]

/// The aliases of the modules that a generated module can import, besides
/// the modules of other models.
pub fn standard_aliases() -> List(String) {
  flatten([
    list.map(api_modules, get_alias),
    list.map(standard_modules(), get_alias),
    [types_alias],
  ])
  |> unique
  |> sort(compare)
}

// --- Types across the models -----------------------------------------------

/// Checks that every file that names one type gives it the same fields, in
/// the same order, with the same types, and that a type of another model
/// is a type that a SQL file of that model returns.
pub fn validate_types(units: List(Unit)) -> List(Problem) {
  let definitions = flat_map(units, get_unit_definitions)
  let mismatches =
    list.group(definitions, get_definition_key)
    |> dict.values
    |> flat_map(compare_definitions)
  let unknown = flat_map(units, get_unknown_types(_, units, definitions))
  list.append(unknown, mismatches)
  |> sort(compare_problems)
}

// --- The module ------------------------------------------------------------

/// Returns the text of the module of one model, with the fingerprint hash of
/// its tables. `check_types` must have accepted the units.
pub fn render(unit: Unit, hash: String) -> Result(String, List(Problem)) {
  let imports = get_model_imports(unit)
  let records = get_unit_records(unit, imports)
  let readers = get_reader_names(unit, records)
  let constraints = get_unit_constraints(unit)
  use Nil <- result.map(validate_names(
    unit,
    imports,
    records,
    constraints,
    readers,
  ))
  let functions =
    list.map(unit.queries, format_function(unit, _, records, readers))
  let code =
    [
      format_fingerprint(unit, hash),
      ..flatten([
        filter_map(records, format_type(unit, _)),
        format_constraints(unit, constraints),
        functions,
        [format_queries(unit, readers)],
        format_readers(records),
      ])
    ]
    |> join("\n\n")
  let #(import_lines, code) =
    unqualify(code, get_import_modules(unit, imports, records))
  [header(unit), format_imports(unit, import_lines, constraints), code]
  |> join("\n\n")
  |> string.append("\n")
}

/// Returns the first line of the module of a model folder, for example
/// `//// Generated by dream_model from src/app/models/user/*.sql. Do not
/// edit.` The command overwrites and removes only files that start with
/// it.
pub fn format_header_line(folder: String) -> String {
  "//// Generated by dream_model from " <> folder <> "/*.sql. Do not edit."
}

/// Returns the folder of the module `database_types` of a model folder:
/// the folder that holds the model folder, for example `src/app/models`
/// for `src/app/models/user`.
pub fn get_types_folder(folder: String) -> String {
  split(folder, "/")
  |> reverse
  |> drop(1)
  |> reverse
  |> join("/")
}

/// Returns the module path of the module `database_types` of a model
/// folder, for example `app/models/database_types`.
pub fn get_types_module(folder: String) -> String {
  case get_types_folder(folder) {
    "src/" <> parent -> parent <> "/" <> types_alias
    _ -> types_alias
  }
}

/// Returns the tables of the schema fingerprint of a model module: each
/// relation of its queries, sorted.
pub fn get_fingerprint_tables(unit: Unit) -> List(String) {
  flat_map(unit.queries, get_query_relations)
  |> unique
  |> sort(compare)
}

/// Returns the types of the schema fingerprint of a model module: each
/// enum, composite type, range and multirange that its queries use, sorted.
pub fn get_fingerprint_types(unit: Unit) -> List(String) {
  flat_map(unit.queries, get_query_types)
  |> unique
  |> sort(compare)
}

// --- Text ------------------------------------------------------------------

/// Returns a Gleam string literal of the text.
pub fn format_string_literal(text: String) -> String {
  let escaped =
    text
    |> replace("\\", "\\\\")
    |> replace("\"", "\\\"")
  "\"" <> escaped <> "\""
}

pub fn get_output_fields(found: Query) -> List(Field) {
  case found.output {
    NoOutput -> []
    ValueOutput(field) -> [field]
    RecordOutput(fields:, ..) -> fields
  }
}

pub fn format_argument_type_text(argument: Argument) -> String {
  format_optional_text(
    format_parameter_type_text(argument.gleam_type, argument.nullable_elements),
    argument.optional,
  )
}

pub fn format_field_type_text(field: Field) -> String {
  let text = case field.elements_promised, field.gleam_type {
    True, ListType(element) -> format_promised_list_text(element)
    _, other -> format_type_text(other)
  }
  format_optional_text(text, field.optional)
}

fn get_unit_definitions(unit: Unit) -> List(Definition) {
  filter_map(unit.queries, find_definition(_, unit))
}

/// The module and the name of the record type of a query, or `Error(Nil)`
/// when the query returns no record.
fn get_query_type(unit: Unit, found: Query) -> Result(#(String, String), Nil) {
  case found.output {
    RecordOutput(type_name:, ..) -> Ok(qualify(unit, type_name))
    _ -> Error(Nil)
  }
}

/// The module and the name of a type. A type that names the model's own
/// module is a type of the model.
fn qualify(unit: Unit, type_name: TypeName) -> #(String, String) {
  case type_name {
    LocalType(type_base) -> #(unit.model.module, type_base)
    ModuleType(module:, name: type_base) -> #(module, type_base)
  }
}

fn compare_group(group: List(Definition)) -> List(Problem) {
  let first = list.first(group)
  drop(group, 1)
  |> filter_map(compare_first_definition(_, first))
}

fn compare_definition(
  first: Definition,
  other: Definition,
) -> Result(Problem, Nil) {
  use difference <- result.map(find_first_difference(
    list.map(first.fields, get_field_signature),
    list.map(other.fields, get_field_signature),
    first.file,
  ))
  Problem(
    file: other.file,
    line: other.line,
    message: "the type "
      <> first.name
      <> " "
      <> difference
      <> "; every file that returns one type must give it the same fields, in the same order, with the same types",
  )
}

fn find_first_difference(
  expected: List(String),
  found: List(String),
  first_file: String,
) -> Result(String, Nil) {
  case expected, found {
    [], [] -> Error(Nil)
    [expected_field, ..], [] ->
      Ok(
        "has no field '"
        <> expected_field
        <> "' here, and "
        <> first_file
        <> " has it",
      )
    [], [found_field, ..] ->
      Ok(
        "has the field '"
        <> found_field
        <> "' here, and "
        <> first_file
        <> " does not",
      )
    [expected_field, ..expected_rest], [found_field, ..found_rest]
      if expected_field == found_field
    -> find_first_difference(expected_rest, found_rest, first_file)
    [expected_field, ..], [found_field, ..] ->
      Ok(
        "has the field '"
        <> found_field
        <> "' here, and '"
        <> expected_field
        <> "' in "
        <> first_file,
      )
  }
}

fn get_field_signature(field: Field) -> String {
  field.name <> ": " <> format_field_type_text(field)
}

fn get_unknown_types(
  unit: Unit,
  units: List(Unit),
  definitions: List(Definition),
) -> List(Problem) {
  filter_map(unit.queries, find_unknown_type(_, unit, units, definitions))
}

/// Returns the refusal of a type of another model, or `Error(Nil)` when a
/// SQL file of that model returns the type.
fn validate_module_type(
  units: List(Unit),
  definitions: List(Definition),
  module: String,
  type_base: String,
) -> Result(String, Nil) {
  let owner = find(units, has_module_name(_, module))
  let defined =
    any(definitions, find_module_reference(_, module, type_base, owner))
  validate_module_owner(owner, defined, module, type_base)
}

fn header(unit: Unit) -> String {
  format_header_line(unit.folder)
}

// --- Imports ---------------------------------------------------------------

/// The modules of other models that the module imports, with their alias.
fn get_model_imports(unit: Unit) -> List(#(String, String)) {
  filter_map(unit.queries, find_import(_, unit))
  |> unique
  |> sort(compare_import_paths)
}

fn get_module_alias(module: String) -> String {
  split(module, "/") |> list.last |> unwrap(module)
}

/// The modules that the code of a generated module can use. A name that two
/// of them give keeps its module on both sides.
fn get_import_modules(
  unit: Unit,
  imports: List(#(String, String)),
  records: List(Record),
) -> List(Import) {
  let models = list.map(imports, get_record_imports(_, records))
  let standard =
    list.append(api_modules, standard_modules())
    |> unique
    |> list.map(format_module_import)
  flatten([
    standard,
    [
      Import(
        path: get_types_module(unit.folder),
        alias: types_alias,
        constructors: [],
        records: [],
      ),
    ],
    models,
  ])
}

fn format_imports(
  unit: Unit,
  import_lines: List(String),
  constraints: List(Constraint),
) -> String {
  let has_option = any(unit.queries, has_optional_value)
  let option_import = get_option_import(constraints, has_option)
  list.append(import_lines, option_import)
  |> sort(compare)
  |> join("\n")
}

// --- Names -----------------------------------------------------------------

/// Refuses a function name that the module uses itself or that a row
/// reader has, a parameter with the name of the row reader of its
/// function, two imported models with the same alias, a type name that the
/// prelude, an import or the constraint type use, two record types with
/// the same row reader, and a unique constraint that gives no constructor
/// of its own.
fn validate_names(
  unit: Unit,
  imports: List(#(String, String)),
  records: List(Record),
  constraints: List(Constraint),
  readers: List(#(String, String)),
) -> Result(Nil, List(Problem)) {
  let aliases = list.map(imports, get_import_alias)
  let reserved_aliases = standard_aliases()
  let taken = list.append(own_names, list.map(records, get_record_reader_name))
  let function_problems =
    filter_map(unit.queries, find_reserved_function(_, taken))
  let argument_problems =
    filter_map(unit.queries, find_reader_collision(_, readers))
  let alias_problems =
    filter_map(imports, find_import_collision(
      _,
      aliases,
      reserved_aliases,
      unit,
    ))
  let field_problems =
    filter_map(unit.queries, find_field_collision(_, aliases, unit))
  let generated = get_generated_names(unit, constraints)
  let type_problems = filter_map(records, find_record_collision(_, generated))
  let reader_problems =
    // index_map supplies the record and index. Check earlier readers from the same module.
    index_map(records, fn(record, index) {
      find_duplicate_reader(record, index, records)
    })
    |> result.values
  case
    flatten([
      function_problems,
      argument_problems,
      alias_problems,
      field_problems,
      type_problems,
      reader_problems,
      get_constraint_problems(unit, records, constraints),
    ])
  {
    [] -> Ok(Nil)
    problems -> Error(problems)
  }
}

fn find_first_module_file(unit: Unit, module: String) -> String {
  find(unit.queries, has_module_reference(_, module))
  |> result.map(get_query_file)
  |> unwrap(unit.folder)
}

// --- Constraints -----------------------------------------------------------

/// The unique constraints of the hints of every file of the model, each
/// once, sorted by name.
fn get_unit_constraints(unit: Unit) -> List(Constraint) {
  flat_map(unit.queries, get_query_constraints)
  |> fold([], add_constraint)
  |> sort(compare_constraint_names)
}

/// The name of the type of the hinted constraints, for example
/// `UserConstraint`.
fn get_constraint_type_name(unit: Unit) -> String {
  unit.model.type_name <> "Constraint"
}

/// The type names that the module writes besides its record types, each
/// with the words that name its use in a refusal.
fn get_generated_names(
  unit: Unit,
  constraints: List(Constraint),
) -> List(#(String, String)) {
  case constraints {
    [] -> []
    [_, ..] -> [#(get_constraint_type_name(unit), "the constraint type")]
  }
}

/// Refuses a constraint name that gives no Gleam name, a constructor that
/// another name of the module uses, and two constraints that give the same
/// constructor.
fn get_constraint_problems(
  unit: Unit,
  records: List(Record),
  constraints: List(Constraint),
) -> List(Problem) {
  let generated = get_generated_names(unit, constraints)
  let local_records = filter_map(records, find_type_name)
  let taken = list.append(generated, local_records)
  // index_map supplies the constraint and index. Include names already used by the model.
  index_map(constraints, fn(constraint, index) {
    find_constraint_problem(constraint, index, constraints, taken)
  })
  |> result.values
}

fn create_constructor_problem(
  constraint: Constraint,
  constructor: String,
  earlier: List(Constraint),
  taken: List(#(String, String)),
) -> Result(String, Nil) {
  let start =
    "the unique constraint '"
    <> constraint.name
    <> "' gives the constructor "
    <> constructor
  let same = find(earlier, has_constructor(_, constructor))
  case contains(reserved_type_names, constructor) {
    True ->
      Ok(
        start
        <> ", which is a type or a constructor of the Gleam prelude or of an import of the generated module; rename the constraint in the schema",
      )
    False -> validate_constructor_alias(taken, constructor, same, start)
  }
}

/// The constraint type and the function `violated`, when the model hints
/// a constraint.
fn format_constraints(
  unit: Unit,
  constraints: List(Constraint),
) -> List(String) {
  let constraint_type = get_constraint_type_name(unit)
  let constructors = list.map(constraints, format_constraint_constructor)
  let branches = list.map(constraints, format_constraint_match)
  case constraints {
    [] -> []
    [_, ..] -> [
      "/// The unique constraints that the `-- unique:` hints of this model name.
pub type "
        <> constraint_type
        <> " {
  "
        <> join(constructors, "\n  ")
        <> "
}",
      "/// Returns the hinted unique constraint that an error of a function of
/// this module names. A violation of each unique constraint gives
/// `dream_errors.Conflict`. Each other error gives `None`, and so does a
/// constraint with no `-- unique:` hint.
" <> format_example(unit.model.module, "violated", ["error"]) <> "
pub fn violated(
  error: dream_errors.Error(error.PostgresError),
) -> Option(" <> constraint_type <> ") {
  case error.get_constraint_name(error) {
" <> join(branches, "\n") <> "
    Some(_) | None -> None
  }
}",
    ]
  }
}

// --- Records ---------------------------------------------------------------

/// The record types that the module reads, in the order of the files.
fn get_unit_records(
  unit: Unit,
  imports: List(#(String, String)),
) -> List(Record) {
  filter_map(unit.queries, find_record_definition(_, unit, imports))
  |> fold([], add_record)
}

fn get_record_alias(
  unit: Unit,
  imports: List(#(String, String)),
  module: String,
) -> Option(String) {
  case module == unit.model.module {
    True -> None
    False -> key_find(imports, module) |> from_result
  }
}

fn format_record_type_text(record: Record) -> String {
  case record.alias {
    Some(alias) -> alias <> "." <> record.name
    None -> record.name
  }
}

fn get_record_reader_name(record: Record) -> String {
  let type_part = format_value_name(record.name) |> unwrap("record")
  case record.alias {
    Some(alias) -> alias <> "_" <> type_part <> reader_suffix
    None -> type_part <> reader_suffix
  }
}

fn find_record(
  records: List(Record),
  unit: Unit,
  type_name: TypeName,
) -> Record {
  let #(module, type_base) = qualify(unit, type_name)
  let is_local = module == unit.model.module
  find(records, is_record_type(_, type_base, is_local))
  |> unwrap(Record(alias: None, name: type_base, fields: [], file: "", line: 1))
}

fn format_type(unit: Unit, record: Record) -> Result(String, Nil) {
  let files =
    filter(unit.queries, has_local_type(_, unit, record))
    |> list.map(get_query_file_name)
  case record.alias {
    Some(_) -> Error(Nil)
    None ->
      Ok(
        "/// A row of "
        <> join_words(files)
        <> ".\npub type "
        <> record.name
        <> " {\n  /// One row returned by "
        <> join_words(files)
        <> ".\n  "
        <> record.name
        <> "("
        <> list.map(record.fields, get_field_signature) |> join(", ")
        <> ")\n}",
      )
  }
}

// --- Row readers -----------------------------------------------------------

/// The name of the row reader of each query with a record output: the
/// reader of its type. Every file that returns a type gives it the same
/// fields, so one reader reads the rows of each of them.
fn get_reader_names(
  unit: Unit,
  records: List(Record),
) -> List(#(String, String)) {
  filter_map(unit.queries, find_reader(_, records, unit))
}

fn format_readers(records: List(Record)) -> List(String) {
  list.map(records, format_named_reader)
}

fn format_reader(
  reader: String,
  record: Record,
  fields: List(Field),
) -> String {
  "fn "
  <> reader
  <> "() -> row.Row("
  <> format_record_type_text(record)
  <> ") {\n"
  <> get_reader_body(record, fields)
  <> "\n}"
}

fn get_reader_body(record: Record, fields: List(Field)) -> String {
  let uses = list.map(fields, format_column_reader)
  let labels = list.map(fields, format_field_label)
  list.append(uses, [
    "  row.row("
    <> format_record_type_text(record)
    <> "("
    <> join(labels, ", ")
    <> "))",
  ])
  |> join("\n")
}

/// The codec of a result column. A column that can be NULL has a
/// `codec.nullable` codec. Each other codec refuses a NULL with an error
/// that names the column, so a `-- not null:` promise needs no more code.
fn get_field_codec(field: Field) -> String {
  let codec = case field.elements_promised, field.gleam_type {
    True, ListType(element) -> format_promised_codec_text(element)
    _, other -> format_codec_text(other)
  }
  format_optional_codec_text(codec, field.optional)
}

fn get_argument_codec(argument: Argument) -> String {
  format_parameter_codec_text(argument.gleam_type, argument.nullable_elements)
  |> format_optional_codec_text(argument.optional)
}

// --- Functions -------------------------------------------------------------

fn format_function(
  unit: Unit,
  found: Query,
  records: List(Record),
  readers: List(#(String, String)),
) -> String {
  let arguments =
    list.append(list.map(found.arguments, format_argument), [
      "connection: pool.Connection",
    ])
    |> join(", ")
  let parameters = list.map(found.arguments, format_parameter)
  let runner = case format_reader_text(found, readers) {
    None -> "  |> query.affected(connection)"
    Some(reader) ->
      "  |> query."
      <> get_runner(found.returns)
      <> "("
      <> reader
      <> ", connection)"
  }
  let lines =
    flatten([
      [
        "/// Generated from " <> get_file_name(found.file) <> ".",
        format_example(
          unit.model.module,
          found.function,
          list.append(list.map(found.arguments, get_argument_name), [
            "connection",
          ]),
        ),
        "pub fn "
          <> found.function
          <> "("
          <> arguments
          <> ") -> Result("
          <> format_return_type_text(unit, found, records)
          <> ", dream_errors.Error(error.PostgresError)) {",
      ],
      list.map(get_query_start(unit, found), indent_line),
      parameters,
      [runner, "}"],
    ])
  join(lines, "\n")
}

/// The first lines of the pipe of a query: its SQL and its name.
fn get_query_start(unit: Unit, found: Query) -> List(String) {
  let query_name =
    format_string_literal(
      get_module_alias(unit.model.module) <> "." <> found.function,
    )
  [
    "query.query(" <> format_string_literal(found.sql) <> ")",
    "|> query.named(" <> query_name <> ")",
  ]
}

/// The row reader of a query that returns columns. A statement that
/// returns no column has none.
fn format_reader_text(
  found: Query,
  readers: List(#(String, String)),
) -> Option(String) {
  case found.output {
    NoOutput -> None
    ValueOutput(field) -> Some("row.single(" <> get_field_codec(field) <> ")")
    RecordOutput(..) ->
      Some({ key_find(readers, found.function) |> unwrap("") } <> "()")
  }
}

fn get_runner(returns: Returns) -> String {
  case returns {
    ReturnsOne | ReturnsNone -> "one"
    ReturnsMaybe -> "load_optional_row"
    ReturnsMany -> "all"
  }
}

fn get_file_name(file: String) -> String {
  split(file, "/") |> list.last |> unwrap(file)
}

fn format_optional_text(text: String, optional: Bool) -> String {
  case optional {
    True -> "Option(" <> text <> ")"
    False -> text
  }
}

/// The type that a function gives. A statement that returns no columns
/// gives the number of rows that it changed.
fn format_return_type_text(
  unit: Unit,
  found: Query,
  records: List(Record),
) -> String {
  let row = format_result_output(found, records, unit)
  get_return_expression(found, row)
}

// --- The fingerprint -------------------------------------------------------

fn format_fingerprint(unit: Unit, hash: String) -> String {
  let tables = list.map(get_fingerprint_tables(unit), format_string_literal)
  let types = list.map(get_fingerprint_types(unit), format_string_literal)
  "/// The tables that the functions of this module read and write, the
/// types that they use, and the fingerprint of their schema when dream_model
/// generated the module. Give it to `boot_check.validate_schema` when the
/// application starts, to stop with a clear message when the schema changed
/// after the generation.
pub const schema_fingerprint = boot_check.SchemaFingerprint(
  module: " <> format_string_literal(unit.model.module) <> ",
  tables: [" <> join(tables, ", ") <> "],
  types: [" <> join(types, ", ") <> "],
  hash: " <> format_string_literal(hash) <> ",
)"
}

// --- The query checks ------------------------------------------------------

/// The function `queries`: the check of each query of the module. A check
/// uses the codec of each parameter and no value, so each value is the
/// placeholder of its codec.
fn format_queries(unit: Unit, readers: List(#(String, String))) -> String {
  let checks = list.map(unit.queries, format_query_check(_, readers, unit))
  "/// The check of each query of this module. Give the checks of every
/// model to `boot_check.validate_queries` when the application starts. It runs
/// no query. It stops with a message that names the query and the column
/// when a query no longer fits the schema.
" <> format_example(unit.model.module, "queries", []) <> "
pub fn queries() -> List(boot_check.QueryCheck) {
  [
" <> join(checks, ",\n") <> "
  ]
}"
}

/// Joins words as a sentence does: `a`, `a and b`, `a, b and c`.
fn join_words(words: List(String)) -> String {
  let last = length(words) - 1
  // index_map supplies a word and index. The final word needs its own separator.
  index_map(words, fn(word, index) { format_word(word, index, last) })
  |> concat
}

fn get_alias(entry: #(String, String)) {
  entry.1
}

fn get_definition_key(definition: Definition) {
  #(definition.module, definition.name)
}

fn compare_definitions(group) {
  compare_group(reverse(group))
}

fn compare_problems(first, second) {
  compare(problem_to_string(first), problem_to_string(second))
}

fn get_query_types(found: Query) {
  found.types
}

fn find_definition(found: Query, unit) {
  case found.output {
    RecordOutput(type_name:, fields:, line:) -> {
      let #(module, type_base) = qualify(unit, type_name)
      Ok(Definition(module:, name: type_base, file: found.file, line:, fields:))
    }
    _ -> Error(Nil)
  }
}

fn find_unknown_type(found: Query, unit: Unit, units, definitions) {
  case found.output {
    RecordOutput(type_name: ModuleType(module:, name: type_base), line:, ..)
      if module != unit.model.module
    ->
      validate_module_type(units, definitions, module, type_base)
      |> result.map(Problem(file: found.file, line:, message: _))
    _ -> Error(Nil)
  }
}

fn has_module_name(unit: Unit, module) -> Bool {
  unit.model.module == module
}

fn is_definition_owner(unit: Unit, definition: Definition) -> Bool {
  starts_with(definition.file, unit.folder <> "/")
}

fn find_module_reference(definition: Definition, module, type_base, owner) {
  is_module_reference(definition, module, type_base)
  && result.map(owner, is_definition_owner(_, definition)) == Ok(True)
}

fn find_import(found: Query, unit: Unit) {
  case found.output {
    RecordOutput(type_name: ModuleType(module:, ..), ..)
      if module != unit.model.module
    -> Ok(#(module, get_module_alias(module)))
    _ -> Error(Nil)
  }
}

fn find_imported_record(record: Record, entry: #(String, String)) {
  case record.alias == Some(entry.1) {
    True -> Ok(record.name)
    False -> Error(Nil)
  }
}

fn get_record_imports(entry: #(String, String), records) {
  let names = filter_map(records, find_imported_record(_, entry))
  Import(path: entry.0, alias: entry.1, constructors: [], records: names)
}

fn has_optional_field(field) -> Bool {
  string.contains(format_field_type_text(field), "Option(")
}

fn has_optional_argument(argument) -> Bool {
  string.contains(format_argument_type_text(argument), "Option(")
}

fn has_optional_value(found: Query) -> Bool {
  has_optional_output(found) || any(found.arguments, has_optional_argument)
}

fn get_import_alias(entry: #(String, String)) {
  entry.1
}

fn find_reserved_function(found: Query, taken) {
  case contains(taken, found.function) {
    True ->
      Ok(Problem(
        file: found.file,
        line: 1,
        message: "the function name '"
          <> found.function
          <> "' is a name that the generated module uses itself; rename the file",
      ))
    False -> Error(Nil)
  }
}

fn has_reader_name(argument: Argument, reader) -> Bool {
  argument.name == reader
}

fn find_reader_collision(found: Query, readers) {
  use reader <- try(key_find(readers, found.function))
  use argument <- result.map(find(found.arguments, has_reader_name(_, reader)))
  Problem(
    file: found.file,
    line: 1,
    message: "the parameter name '"
      <> argument.name
      <> "' is the name of the row reader of the generated function; choose another name with a '-- params:' hint",
  )
}

fn has_alias(alias, entry: #(String, String)) -> Bool {
  alias == entry.1
}

fn find_import_collision(
  entry: #(String, String),
  aliases,
  reserved_aliases,
  unit,
) {
  let clashes = has_reserved_alias(aliases, entry, reserved_aliases)
  case clashes {
    True ->
      Ok(Problem(
        file: find_first_module_file(unit, entry.0),
        line: 1,
        message: "the module "
          <> entry.0
          <> " would be imported as '"
          <> entry.1
          <> "', which another import of this model uses; name the type of another model whose module ends in another name",
      ))
    False -> Error(Nil)
  }
}

fn find_field_collision(found: Query, aliases, unit: Unit) {
  let clashing =
    get_output_fields(found)
    |> find(is_alias(_, aliases))
  case found.output, clashing {
    RecordOutput(type_name: ModuleType(module:, ..), line:, ..), Ok(field)
      if module != unit.model.module
    ->
      Ok(Problem(
        file: found.file,
        line:,
        message: "the field '"
          <> field.name
          <> "' has the name of the imported module "
          <> module
          <> ", which its row reader uses; rename the column with AS in the SQL",
      ))
    _, _ -> Error(Nil)
  }
}

fn create_record_problem(used, record: Record) {
  Problem(
    file: record.file,
    line: record.line,
    message: "the type name '"
      <> record.name
      <> "' is the name of "
      <> used
      <> " of the generated module; write another type name in the 'returns' hint, for example 'returns: one "
      <> record.name
      <> "Row', or rename the model folder",
  )
}

fn find_record_collision(record: Record, generated) {
  case record.alias, contains(reserved_type_names, record.name) {
    None, False ->
      key_find(generated, record.name)
      |> result.map(create_record_problem(_, record))
    None, True ->
      Ok(Problem(
        file: record.file,
        line: record.line,
        message: "the type name '"
          <> record.name
          <> "' is a type or a constructor of the Gleam prelude or of an import of the generated module; write another type name in the 'returns' hint, for example 'returns: one "
          <> record.name
          <> "Row', or rename the model folder",
      ))
    _, _ -> Error(Nil)
  }
}

fn has_reader(earlier, reader) -> Bool {
  get_record_reader_name(earlier) == reader
}

fn create_reader_problem(earlier, record: Record, reader) {
  Problem(
    file: record.file,
    line: record.line,
    message: "the types "
      <> format_record_type_text(earlier)
      <> " and "
      <> format_record_type_text(record)
      <> " would both get the row reader "
      <> reader
      <> "; rename one of the types",
  )
}

fn find_duplicate_reader(record, index, records) {
  let reader = get_record_reader_name(record)
  take(records, index)
  |> find(has_reader(_, reader))
  |> result.map(create_reader_problem(_, record, reader))
}

fn has_module_reference(found: Query, module) -> Bool {
  case found.output {
    RecordOutput(type_name: ModuleType(module: found_module, ..), ..) ->
      found_module == module
    _ -> False
  }
}

fn get_query_file(found: Query) {
  found.file
}

fn create_constraint(constraint, found: Query) {
  Constraint(
    name: constraint,
    constructor: format_value_name(constraint)
      |> result.map(format_type_name),
    file: found.file,
  )
}

fn has_constraint_name(earlier: Constraint, constraint: Constraint) -> Bool {
  earlier.name == constraint.name
}

fn add_constraint(kept, constraint) {
  case any(kept, has_constraint_name(_, constraint)) {
    True -> kept
    False -> list.append(kept, [constraint])
  }
}

fn find_type_name(record: Record) {
  case record.alias {
    None -> Ok(#(record.name, "the record type " <> record.name))
    Some(_) -> Error(Nil)
  }
}

fn find_constraint_problem(constraint: Constraint, index, constraints, taken) {
  case constraint.constructor {
    Error(Nil) ->
      Ok(Problem(
        file: constraint.file,
        line: 1,
        message: "the unique constraint '"
          <> constraint.name
          <> "' gives no Gleam constructor name, because the name holds no letter or digit, or starts with a digit; rename the constraint in the schema",
      ))
    Ok(constructor) ->
      create_constructor_problem(
        constraint,
        constructor,
        take(constraints, index),
        taken,
      )
      |> result.map(Problem(file: constraint.file, line: 1, message: _))
  }
}

fn has_constructor(other: Constraint, constructor) -> Bool {
  other.constructor == Ok(constructor)
}

fn format_constraint_match(constraint: Constraint) {
  "    Some("
  <> format_string_literal(constraint.name)
  <> ") -> Some("
  <> unwrap(constraint.constructor, "")
  <> ")"
}

fn find_record_definition(found: Query, unit, imports) {
  case found.output {
    RecordOutput(type_name:, fields:, line:) -> {
      let #(module, type_base) = qualify(unit, type_name)
      Ok(Record(
        alias: get_record_alias(unit, imports, module),
        name: type_base,
        fields:,
        file: found.file,
        line:,
      ))
    }
    _ -> Error(Nil)
  }
}

fn has_record_name(earlier: Record, record: Record) -> Bool {
  earlier.alias == record.alias && earlier.name == record.name
}

fn add_record(kept, record) {
  case any(kept, has_record_name(_, record)) {
    True -> kept
    False -> list.append(kept, [record])
  }
}

fn is_record_type(record: Record, type_base, is_local) -> Bool {
  record.name == type_base && { record.alias == None } == is_local
}

fn has_local_type(found, unit: Unit, record: Record) -> Bool {
  get_query_type(unit, found) == Ok(#(unit.model.module, record.name))
}

fn find_reader(found: Query, records, unit) {
  case found.output {
    RecordOutput(type_name:, ..) ->
      Ok(#(
        found.function,
        get_record_reader_name(find_record(records, unit, type_name)),
      ))
    _ -> Error(Nil)
  }
}

fn format_named_reader(record: Record) {
  format_reader(get_record_reader_name(record), record, record.fields)
}

fn format_column_reader(field: Field) {
  "  use " <> field.name <> " <- row.column(" <> get_field_codec(field) <> ")"
}

fn format_field_label(field: Field) {
  field.name <> ":"
}

fn format_argument(argument: Argument) {
  argument.name <> ": " <> format_argument_type_text(argument)
}

fn format_parameter(argument: Argument) {
  "  |> query.parameter("
  <> get_argument_codec(argument)
  <> ", "
  <> argument.name
  <> ")"
}

fn indent_line(line) {
  "    " <> line
}

fn format_placeholder(argument) {
  let codec = get_argument_codec(argument)
  "    |> query.parameter("
  <> codec
  <> ", "
  <> codec_alias
  <> ".get_codec_placeholder("
  <> codec
  <> "))"
}

fn format_query_check(found: Query, readers, unit) {
  let parameters = list.map(found.arguments, format_placeholder)
  let check = case format_reader_text(found, readers) {
    None -> "    |> boot_check.command_check"
    Some(reader) -> "    |> boot_check.query_check(" <> reader <> ")"
  }
  flatten([
    list.map(get_query_start(unit, found), indent_line),
    parameters,
    [check],
  ])
  |> join("\n")
}

fn format_word(word, index, last) {
  case index {
    0 -> word
    _ if index == last -> " and " <> word
    _ -> ", " <> word
  }
}

fn validate_module_owner(
  owner: Result(Unit, Nil),
  defined: Bool,
  module: String,
  type_base: String,
) -> Result(String, Nil) {
  case owner, defined {
    Error(Nil), _ ->
      Ok(
        module
        <> " is not a model that dream_model generates in this run; the type "
        <> module
        <> "."
        <> type_base
        <> " must come from a model folder",
      )
    Ok(_), False ->
      Ok(
        "no .sql file of "
        <> module
        <> " returns the type "
        <> type_base
        <> "; name a type that a file of that model returns",
      )
    Ok(_), True -> Error(Nil)
  }
}

fn get_option_import(
  constraints: List(Constraint),
  has_option: Bool,
) -> List(String) {
  case constraints, has_option {
    [_, ..], _ -> ["import gleam/option.{type Option, None, Some}"]
    [], True -> ["import gleam/option.{type Option}"]
    [], False -> []
  }
}

fn validate_constructor_alias(
  taken: List(#(String, String)),
  constructor: String,
  same: Result(Constraint, Nil),
  start: String,
) -> Result(String, Nil) {
  case key_find(taken, constructor), same {
    Ok(used), Ok(_) | Ok(used), Error(Nil) ->
      Ok(
        start
        <> ", which is the name of "
        <> used
        <> " of the generated module; rename the constraint in the schema",
      )
    Error(Nil), Ok(other) ->
      Ok(
        start
        <> ", and so does the unique constraint '"
        <> other.name
        <> "'; rename one of them in the schema",
      )
    Error(Nil), Error(Nil) -> Error(Nil)
  }
}

fn format_result_output(
  found: Query,
  records: List(Record),
  unit: Unit,
) -> String {
  case found.output {
    NoOutput -> "Int"
    ValueOutput(field) -> format_field_type_text(field)
    RecordOutput(type_name:, ..) ->
      format_record_type_text(find_record(records, unit, type_name))
  }
}

fn is_module_reference(
  definition: Definition,
  module: String,
  type_base: String,
) -> Bool {
  definition.module == module && definition.name == type_base
}

fn has_optional_output(found: Query) -> Bool {
  found.returns == ReturnsMaybe
  || any(get_output_fields(found), has_optional_field)
}

fn has_reserved_alias(
  aliases: List(String),
  entry: #(String, String),
  reserved_aliases: List(String),
) -> Bool {
  count(aliases, has_alias(_, entry)) > 1 || contains(reserved_aliases, entry.1)
}

fn get_return_expression(found: Query, row: String) -> String {
  case found.returns {
    ReturnsOne | ReturnsNone -> row
    ReturnsMaybe -> "Option(" <> row <> ")"
    ReturnsMany -> "List(" <> row <> ")"
  }
}

fn format_constraint_constructor(constraint: Constraint) -> String {
  "/// PostgreSQL reported a violation of "
  <> format_string_literal(constraint.name)
  <> ".\n  "
  <> unwrap(constraint.constructor, "")
}

fn compare_first_definition(other: Definition, first: Result(Definition, Nil)) {
  try(first, compare_definition(_, other))
}

fn compare_import_paths(first: #(String, String), second: #(String, String)) {
  compare(first.0, second.0)
}

fn get_query_constraints(found: Query) {
  list.map(found.unique, create_constraint(_, found))
}

fn compare_constraint_names(first: Constraint, second: Constraint) {
  compare(first.name, second.name)
}

fn get_query_file_name(found: Query) {
  get_file_name(found.file)
}

fn is_alias(field: Field, aliases: List(String)) -> Bool {
  contains(aliases, field.name)
}
