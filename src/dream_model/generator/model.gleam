//// Writes the Gleam module of one model folder from the descriptions of its
//// SQL files, and checks the record types across every model.
////
//// The text that `render` returns is valid Gleam. The command formats it
//// with `gleam format` before it writes it.

import dream_model/generator/gleam_type.{
  ListType, codec_alias, codec_text, optional_codec_text, parameter_codec_text,
  parameter_type_text, promised_codec_text, promised_list_text, standard_modules,
  type_text, types_alias,
}
import dream_model/generator/name
import dream_model/generator/query.{
  type Argument, type Field, type Model, type Problem, type Query, NoOutput,
  Problem, RecordOutput, ValueOutput, problem_to_string,
}
import dream_model/generator/query_hint.{
  type Returns, type TypeName, LocalType, ModuleType, ReturnsMany, ReturnsMaybe,
  ReturnsNone, ReturnsOne,
}
import dream_model/generator/unqualified.{type Import, Import, unqualify}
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

/// The aliases of the modules that a generated module can import, besides
/// the modules of other models.
pub fn standard_aliases() -> List(String) {
  flatten([
    list.map(api_modules, fn(entry) { entry.1 }),
    list.map(standard_modules(), fn(entry) { entry.1 }),
    [types_alias],
  ])
  |> unique
  |> sort(compare)
}

/// The type and constructor names that a type of the module itself cannot
/// take: the types and constructors of the Gleam prelude, and the names
/// that the module imports without a module (`Option`, `Some`, `None`). A
/// record type gives a constructor of its own name, so each of them would
/// shadow one that the module uses.
pub const reserved_type_names = [
  "BitArray", "Bool", "Error", "False", "Float", "Int", "List", "Nil", "None",
  "Ok", "Option", "Result", "Some", "String", "True", "UtfCodepoint",
]

// --- Types across the models -----------------------------------------------

/// Checks that every file that names one type gives it the same fields, in
/// the same order, with the same types, and that a type of another model
/// is a type that a SQL file of that model returns.
pub fn check_types(units: List(Unit)) -> List(Problem) {
  let definitions = flat_map(units, unit_definitions)
  let mismatches =
    list.group(definitions, fn(definition) {
      #(definition.module, definition.name)
    })
    |> dict.values
    |> flat_map(fn(group) { compare_group(reverse(group)) })
  let unknown =
    flat_map(units, fn(unit) { unknown_types(unit, units, definitions) })
  list.append(unknown, mismatches)
  |> sort(fn(first, second) {
    compare(problem_to_string(first), problem_to_string(second))
  })
}

fn unit_definitions(unit: Unit) -> List(Definition) {
  filter_map(unit.queries, fn(found) {
    case found.output {
      RecordOutput(type_name:, fields:, line:) -> {
        let #(module, type_base) = qualify(unit, type_name)
        Ok(Definition(
          module:,
          name: type_base,
          file: found.file,
          line:,
          fields:,
        ))
      }
      _ -> Error(Nil)
    }
  })
}

/// The module and the name of the record type of a query, or `Error(Nil)`
/// when the query returns no record.
fn query_type(unit: Unit, found: Query) -> Result(#(String, String), Nil) {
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
  |> filter_map(fn(other) { try(first, compare_definition(_, other)) })
}

fn compare_definition(
  first: Definition,
  other: Definition,
) -> Result(Problem, Nil) {
  use difference <- result.map(first_difference(
    list.map(first.fields, field_signature),
    list.map(other.fields, field_signature),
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

fn first_difference(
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
    -> first_difference(expected_rest, found_rest, first_file)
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

fn field_signature(field: Field) -> String {
  field.name <> ": " <> field_type_text(field)
}

fn unknown_types(
  unit: Unit,
  units: List(Unit),
  definitions: List(Definition),
) -> List(Problem) {
  filter_map(unit.queries, fn(found) {
    case found.output {
      RecordOutput(type_name: ModuleType(module:, name: type_base), line:, ..)
        if module != unit.model.module
      ->
        check_module_type(units, definitions, module, type_base)
        |> result.map(Problem(file: found.file, line:, message: _))
      _ -> Error(Nil)
    }
  })
}

/// Returns the refusal of a type of another model, or `Error(Nil)` when a
/// SQL file of that model returns the type.
fn check_module_type(
  units: List(Unit),
  definitions: List(Definition),
  module: String,
  type_base: String,
) -> Result(String, Nil) {
  let owner = find(units, fn(unit) { unit.model.module == module })
  let defined =
    any(definitions, fn(definition) {
      definition.module == module
      && definition.name == type_base
      && result.map(owner, fn(unit) {
        starts_with(definition.file, unit.folder <> "/")
      })
      == Ok(True)
    })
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

// --- The module ------------------------------------------------------------

/// Returns the text of the module of one model, with the fingerprint hash of
/// its tables. `check_types` must have accepted the units.
pub fn render(unit: Unit, hash: String) -> Result(String, List(Problem)) {
  let imports = model_imports(unit)
  let records = unit_records(unit, imports)
  let readers = reader_names(unit, records)
  let constraints = unit_constraints(unit)
  use Nil <- result.map(check_names(
    unit,
    imports,
    records,
    constraints,
    readers,
  ))
  let functions =
    list.map(unit.queries, render_function(unit, _, records, readers))
  let code =
    [
      render_fingerprint(unit, hash),
      ..flatten([
        filter_map(records, render_type(unit, _)),
        render_constraints(unit, constraints),
        functions,
        render_readers(records),
        [render_queries(unit, readers)],
      ])
    ]
    |> join("\n\n")
  let #(import_lines, code) =
    unqualify(code, import_modules(unit, imports, records))
  [header(unit), render_imports(unit, import_lines, constraints), code]
  |> join("\n\n")
  |> string.append("\n")
}

fn header(unit: Unit) -> String {
  header_line(unit.folder)
}

/// Returns the first line of the module of a model folder, for example
/// `//// Generated by dream_model from src/app/models/user/*.sql. Do not
/// edit.` The command overwrites and removes only files that start with
/// it.
pub fn header_line(folder: String) -> String {
  "//// Generated by dream_model from " <> folder <> "/*.sql. Do not edit."
}

// --- Imports ---------------------------------------------------------------

/// The modules of other models that the module imports, with their alias.
fn model_imports(unit: Unit) -> List(#(String, String)) {
  filter_map(unit.queries, fn(found) {
    case found.output {
      RecordOutput(type_name: ModuleType(module:, ..), ..)
        if module != unit.model.module
      -> Ok(#(module, module_alias(module)))
      _ -> Error(Nil)
    }
  })
  |> unique
  |> sort(fn(first, second) { compare(first.0, second.0) })
}

fn module_alias(module: String) -> String {
  split(module, "/") |> list.last |> unwrap(module)
}

/// The modules that the code of a generated module can use. A name that two
/// of them give keeps its module on both sides.
fn import_modules(
  unit: Unit,
  imports: List(#(String, String)),
  records: List(Record),
) -> List(Import) {
  let models =
    list.map(imports, fn(entry) {
      let names =
        filter_map(records, fn(record) {
          case record.alias == Some(entry.1) {
            True -> Ok(record.name)
            False -> Error(Nil)
          }
        })
      Import(path: entry.0, alias: entry.1, constructors: [], records: names)
    })
  let standard =
    list.append(api_modules, standard_modules())
    |> unique
    |> list.map(fn(entry) {
      let constructors = case entry.1 {
        "boot_check" -> ["SchemaFingerprint"]
        _ -> []
      }
      Import(path: entry.0, alias: entry.1, constructors:, records: [])
    })
  flatten([
    standard,
    [
      Import(
        path: types_module(unit.folder),
        alias: types_alias,
        constructors: [],
        records: [],
      ),
    ],
    models,
  ])
}

/// Returns the folder of the module `database_types` of a model folder:
/// the folder that holds the model folder, for example `src/app/models`
/// for `src/app/models/user`.
pub fn types_folder(folder: String) -> String {
  split(folder, "/")
  |> reverse
  |> drop(1)
  |> reverse
  |> join("/")
}

/// Returns the module path of the module `database_types` of a model
/// folder, for example `app/models/database_types`.
pub fn types_module(folder: String) -> String {
  case types_folder(folder) {
    "src/" <> parent -> parent <> "/" <> types_alias
    _ -> types_alias
  }
}

fn render_imports(
  unit: Unit,
  import_lines: List(String),
  constraints: List(Constraint),
) -> String {
  let has_option =
    any(unit.queries, fn(found) {
      found.returns == ReturnsMaybe
      || any(output_fields(found), fn(field) {
        string.contains(field_type_text(field), "Option(")
      })
      || any(found.arguments, fn(argument) {
        string.contains(argument_type_text(argument), "Option(")
      })
    })
  let option_import = case constraints, has_option {
    [_, ..], _ -> ["import gleam/option.{type Option, None, Some}"]
    [], True -> ["import gleam/option.{type Option}"]
    [], False -> []
  }
  list.append(import_lines, option_import)
  |> sort(compare)
  |> join("\n")
}

fn output_fields(found: Query) -> List(Field) {
  case found.output {
    NoOutput -> []
    ValueOutput(field) -> [field]
    RecordOutput(fields:, ..) -> fields
  }
}

// --- Names -----------------------------------------------------------------

/// Refuses a function name that the module uses itself or that a row
/// reader has, a parameter with the name of the row reader of its
/// function, two imported models with the same alias, a type name that the
/// prelude, an import or the constraint type use, two record types with
/// the same row reader, and a unique constraint that gives no constructor
/// of its own.
fn check_names(
  unit: Unit,
  imports: List(#(String, String)),
  records: List(Record),
  constraints: List(Constraint),
  readers: List(#(String, String)),
) -> Result(Nil, List(Problem)) {
  let aliases = list.map(imports, fn(entry) { entry.1 })
  let reserved_aliases = standard_aliases()
  let taken = list.append(own_names, list.map(records, record_reader_name))
  let function_problems =
    filter_map(unit.queries, fn(found) {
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
    })
  let argument_problems =
    filter_map(unit.queries, fn(found) {
      use reader <- try(key_find(readers, found.function))
      use argument <- result.map(
        find(found.arguments, fn(argument) { argument.name == reader }),
      )
      Problem(
        file: found.file,
        line: 1,
        message: "the parameter name '"
          <> argument.name
          <> "' is the name of the row reader of the generated function; choose another name with a '-- params:' hint",
      )
    })
  let alias_problems =
    filter_map(imports, fn(entry) {
      let clashes =
        count(aliases, fn(alias) { alias == entry.1 }) > 1
        || contains(reserved_aliases, entry.1)
      case clashes {
        True ->
          Ok(Problem(
            file: first_file_of_module(unit, entry.0),
            line: 1,
            message: "the module "
              <> entry.0
              <> " would be imported as '"
              <> entry.1
              <> "', which another import of this model uses; name the type of another model whose module ends in another name",
          ))
        False -> Error(Nil)
      }
    })
  let field_problems =
    filter_map(unit.queries, fn(found) {
      let clashing =
        output_fields(found)
        |> find(fn(field) { contains(aliases, field.name) })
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
    })
  let generated = generated_names(unit, constraints)
  let type_problems =
    filter_map(records, fn(record) {
      case record.alias, contains(reserved_type_names, record.name) {
        None, False ->
          key_find(generated, record.name)
          |> result.map(fn(used) {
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
          })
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
    })
  let reader_problems =
    index_map(records, fn(record, index) {
      let reader = record_reader_name(record)
      take(records, index)
      |> find(fn(earlier) { record_reader_name(earlier) == reader })
      |> result.map(fn(earlier) {
        Problem(
          file: record.file,
          line: record.line,
          message: "the types "
            <> record_type_text(earlier)
            <> " and "
            <> record_type_text(record)
            <> " would both get the row reader "
            <> reader
            <> "; rename one of the types",
        )
      })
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
      constraint_problems(unit, records, constraints),
    ])
  {
    [] -> Ok(Nil)
    problems -> Error(problems)
  }
}

fn first_file_of_module(unit: Unit, module: String) -> String {
  find(unit.queries, fn(found) {
    case found.output {
      RecordOutput(type_name: ModuleType(module: found_module, ..), ..) ->
        found_module == module
      _ -> False
    }
  })
  |> result.map(fn(found) { found.file })
  |> unwrap(unit.folder)
}

// --- Constraints -----------------------------------------------------------

/// The unique constraints of the hints of every file of the model, each
/// once, sorted by name.
fn unit_constraints(unit: Unit) -> List(Constraint) {
  flat_map(unit.queries, fn(found) {
    list.map(found.unique, fn(constraint) {
      Constraint(
        name: constraint,
        constructor: name.to_value_name(constraint)
          |> result.map(name.to_type_name),
        file: found.file,
      )
    })
  })
  |> fold([], fn(kept: List(Constraint), constraint) {
    case any(kept, fn(earlier) { earlier.name == constraint.name }) {
      True -> kept
      False -> list.append(kept, [constraint])
    }
  })
  |> sort(fn(first, second) { compare(first.name, second.name) })
}

/// The name of the type of the hinted constraints, for example
/// `UserConstraint`.
fn constraint_type_name(unit: Unit) -> String {
  unit.model.type_name <> "Constraint"
}

/// The type names that the module writes besides its record types, each
/// with the words that name its use in a refusal.
fn generated_names(
  unit: Unit,
  constraints: List(Constraint),
) -> List(#(String, String)) {
  case constraints {
    [] -> []
    [_, ..] -> [#(constraint_type_name(unit), "the constraint type")]
  }
}

/// Refuses a constraint name that gives no Gleam name, a constructor that
/// another name of the module uses, and two constraints that give the same
/// constructor.
fn constraint_problems(
  unit: Unit,
  records: List(Record),
  constraints: List(Constraint),
) -> List(Problem) {
  let generated = generated_names(unit, constraints)
  let local_records =
    filter_map(records, fn(record) {
      case record.alias {
        None -> Ok(#(record.name, "the record type " <> record.name))
        Some(_) -> Error(Nil)
      }
    })
  let taken = list.append(generated, local_records)
  index_map(constraints, fn(constraint, index) {
    let problem = fn(message) {
      Problem(file: constraint.file, line: 1, message:)
    }
    case constraint.constructor {
      Error(Nil) ->
        Ok(problem(
          "the unique constraint '"
          <> constraint.name
          <> "' gives no Gleam constructor name, because the name holds no letter or digit, or starts with a digit; rename the constraint in the schema",
        ))
      Ok(constructor) ->
        constructor_problem(
          constraint,
          constructor,
          take(constraints, index),
          taken,
        )
        |> result.map(problem)
    }
  })
  |> result.values
}

fn constructor_problem(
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
  let same = find(earlier, fn(other) { other.constructor == Ok(constructor) })
  case contains(reserved_type_names, constructor) {
    True ->
      Ok(
        start
        <> ", which is a type or a constructor of the Gleam prelude or of an import of the generated module; rename the constraint in the schema",
      )
    False ->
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
}

/// The constraint type and the function `violated`, when the model hints
/// a constraint.
fn render_constraints(
  unit: Unit,
  constraints: List(Constraint),
) -> List(String) {
  let constraint_type = constraint_type_name(unit)
  let constructors =
    list.map(constraints, fn(constraint) { unwrap(constraint.constructor, "") })
  let branches =
    list.map(constraints, fn(constraint) {
      "    Some("
      <> string_literal(constraint.name)
      <> ") -> Some("
      <> unwrap(constraint.constructor, "")
      <> ")"
    })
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
fn unit_records(unit: Unit, imports: List(#(String, String))) -> List(Record) {
  filter_map(unit.queries, fn(found) {
    case found.output {
      RecordOutput(type_name:, fields:, line:) -> {
        let #(module, type_base) = qualify(unit, type_name)
        Ok(Record(
          alias: record_alias(unit, imports, module),
          name: type_base,
          fields:,
          file: found.file,
          line:,
        ))
      }
      _ -> Error(Nil)
    }
  })
  |> fold([], fn(kept: List(Record), record) {
    case
      any(kept, fn(earlier) {
        earlier.alias == record.alias && earlier.name == record.name
      })
    {
      True -> kept
      False -> list.append(kept, [record])
    }
  })
}

fn record_alias(
  unit: Unit,
  imports: List(#(String, String)),
  module: String,
) -> Option(String) {
  case module == unit.model.module {
    True -> None
    False -> key_find(imports, module) |> from_result
  }
}

fn record_type_text(record: Record) -> String {
  case record.alias {
    Some(alias) -> alias <> "." <> record.name
    None -> record.name
  }
}

fn record_reader_name(record: Record) -> String {
  let type_part = name.to_value_name(record.name) |> unwrap("record")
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
  find(records, fn(record) {
    record.name == type_base && { record.alias == None } == is_local
  })
  |> unwrap(Record(alias: None, name: type_base, fields: [], file: "", line: 1))
}

fn render_type(unit: Unit, record: Record) -> Result(String, Nil) {
  let files =
    filter(unit.queries, fn(found) {
      query_type(unit, found) == Ok(#(unit.model.module, record.name))
    })
    |> list.map(fn(found) { file_name(found.file) })
  case record.alias {
    Some(_) -> Error(Nil)
    None ->
      Ok(
        "/// A row of "
        <> join_words(files)
        <> ".\npub type "
        <> record.name
        <> " {\n  "
        <> record.name
        <> "("
        <> list.map(record.fields, field_signature) |> join(", ")
        <> ")\n}",
      )
  }
}

// --- Row readers -----------------------------------------------------------

/// The name of the row reader of each query with a record output: the
/// reader of its type. Every file that returns a type gives it the same
/// fields, so one reader reads the rows of each of them.
fn reader_names(unit: Unit, records: List(Record)) -> List(#(String, String)) {
  filter_map(unit.queries, fn(found) {
    case found.output {
      RecordOutput(type_name:, ..) ->
        Ok(#(
          found.function,
          record_reader_name(find_record(records, unit, type_name)),
        ))
      _ -> Error(Nil)
    }
  })
}

fn render_readers(records: List(Record)) -> List(String) {
  list.map(records, fn(record) {
    render_reader(record_reader_name(record), record, record.fields)
  })
}

fn render_reader(
  reader: String,
  record: Record,
  fields: List(Field),
) -> String {
  "fn "
  <> reader
  <> "() -> row.Row("
  <> record_type_text(record)
  <> ") {\n"
  <> reader_body(record, fields)
  <> "\n}"
}

fn reader_body(record: Record, fields: List(Field)) -> String {
  let uses =
    list.map(fields, fn(field) {
      "  use " <> field.name <> " <- row.column(" <> field_codec(field) <> ")"
    })
  let labels = list.map(fields, fn(field) { field.name <> ":" })
  list.append(uses, [
    "  row.row("
    <> record_type_text(record)
    <> "("
    <> join(labels, ", ")
    <> "))",
  ])
  |> join("\n")
}

/// The codec of a result column. A column that can be NULL has a
/// `codec.nullable` codec. Each other codec refuses a NULL with an error
/// that names the column, so a `-- not null:` promise needs no more code.
fn field_codec(field: Field) -> String {
  let codec = case field.elements_promised, field.gleam_type {
    True, ListType(element) -> promised_codec_text(element)
    _, other -> codec_text(other)
  }
  optional_codec_text(codec, field.optional)
}

fn argument_codec(argument: Argument) -> String {
  parameter_codec_text(argument.gleam_type, argument.nullable_elements)
  |> optional_codec_text(argument.optional)
}

// --- Functions -------------------------------------------------------------

fn render_function(
  unit: Unit,
  found: Query,
  records: List(Record),
  readers: List(#(String, String)),
) -> String {
  let arguments =
    [
      "connection: pool.Connection",
      ..list.map(found.arguments, fn(argument) {
        argument.name <> ": " <> argument_type_text(argument)
      })
    ]
    |> join(", ")
  let parameters =
    list.map(found.arguments, fn(argument) {
      "  |> query.parameter("
      <> argument_codec(argument)
      <> ", "
      <> argument.name
      <> ")"
    })
  let runner = case reader_text(found, readers) {
    None -> "  |> query.affected(connection)"
    Some(reader) ->
      "  |> query."
      <> runner_of(found.returns)
      <> "("
      <> reader
      <> ", connection)"
  }
  let lines =
    flatten([
      [
        "/// Generated from " <> file_name(found.file) <> ".",
        "pub fn "
          <> found.function
          <> "("
          <> arguments
          <> ") -> Result("
          <> return_type_text(unit, found, records)
          <> ", dream_errors.Error(error.PostgresError)) {",
      ],
      list.map(query_start(unit, found), fn(line) { "  " <> line }),
      parameters,
      [runner, "}"],
    ])
  join(lines, "\n")
}

/// The first lines of the pipe of a query: its SQL and its name.
fn query_start(unit: Unit, found: Query) -> List(String) {
  let query_name =
    string_literal(module_alias(unit.model.module) <> "." <> found.function)
  [
    "query.query(" <> string_literal(found.sql) <> ")",
    "|> query.named(" <> query_name <> ")",
  ]
}

/// The row reader of a query that returns columns. A statement that
/// returns no column has none.
fn reader_text(
  found: Query,
  readers: List(#(String, String)),
) -> Option(String) {
  case found.output {
    NoOutput -> None
    ValueOutput(field) -> Some("row.single(" <> field_codec(field) <> ")")
    RecordOutput(..) ->
      Some({ key_find(readers, found.function) |> unwrap("") } <> "()")
  }
}

fn runner_of(returns: Returns) -> String {
  case returns {
    ReturnsOne | ReturnsNone -> "one"
    ReturnsMaybe -> "maybe_one"
    ReturnsMany -> "all"
  }
}

fn file_name(file: String) -> String {
  split(file, "/") |> list.last |> unwrap(file)
}

fn argument_type_text(argument: Argument) -> String {
  optional_text(
    parameter_type_text(argument.gleam_type, argument.nullable_elements),
    argument.optional,
  )
}

fn field_type_text(field: Field) -> String {
  let text = case field.elements_promised, field.gleam_type {
    True, ListType(element) -> promised_list_text(element)
    _, other -> type_text(other)
  }
  optional_text(text, field.optional)
}

fn optional_text(text: String, optional: Bool) -> String {
  case optional {
    True -> "Option(" <> text <> ")"
    False -> text
  }
}

/// The type that a function gives. A statement that returns no columns
/// gives the number of rows that it changed.
fn return_type_text(unit: Unit, found: Query, records: List(Record)) -> String {
  let row = case found.output {
    NoOutput -> "Int"
    ValueOutput(field) -> field_type_text(field)
    RecordOutput(type_name:, ..) ->
      record_type_text(find_record(records, unit, type_name))
  }
  case found.returns {
    ReturnsOne | ReturnsNone -> row
    ReturnsMaybe -> "Option(" <> row <> ")"
    ReturnsMany -> "List(" <> row <> ")"
  }
}

// --- The fingerprint -------------------------------------------------------

fn render_fingerprint(unit: Unit, hash: String) -> String {
  let tables = list.map(fingerprint_tables(unit), string_literal)
  let types = list.map(fingerprint_types(unit), string_literal)
  "/// The tables that the functions of this module read and write, the
/// types that they use, and the fingerprint of their schema when dream_model
/// generated the module. Give it to `boot_check.check_schema` when the
/// application starts, to stop with a clear message when the schema changed
/// after the generation.
pub const schema_fingerprint = boot_check.SchemaFingerprint(
  module: " <> string_literal(unit.model.module) <> ",
  tables: [" <> join(tables, ", ") <> "],
  types: [" <> join(types, ", ") <> "],
  hash: " <> string_literal(hash) <> ",
)"
}

/// Returns the tables of the schema fingerprint of a model module: each
/// relation of its queries, sorted.
pub fn fingerprint_tables(unit: Unit) -> List(String) {
  flat_map(unit.queries, fn(found) { found.relations })
  |> unique
  |> sort(compare)
}

/// Returns the types of the schema fingerprint of a model module: each
/// enum, composite type, range and multirange that its queries use, sorted.
pub fn fingerprint_types(unit: Unit) -> List(String) {
  flat_map(unit.queries, fn(found) { found.types })
  |> unique
  |> sort(compare)
}

// --- The query checks ------------------------------------------------------

/// The function `queries`: the check of each query of the module. A check
/// uses the codec of each parameter and no value, so each value is the
/// placeholder of its codec.
fn render_queries(unit: Unit, readers: List(#(String, String))) -> String {
  let checks =
    list.map(unit.queries, fn(found) {
      let parameters =
        list.map(found.arguments, fn(argument) {
          let codec = argument_codec(argument)
          "    |> query.parameter("
          <> codec
          <> ", "
          <> codec_alias
          <> ".get_codec_placeholder("
          <> codec
          <> "))"
        })
      let check = case reader_text(found, readers) {
        None -> "    |> boot_check.command_check"
        Some(reader) -> "    |> boot_check.query_check(" <> reader <> ")"
      }
      flatten([
        list.map(query_start(unit, found), fn(line) { "    " <> line }),
        parameters,
        [check],
      ])
      |> join("\n")
    })
  "/// The check of each query of this module. Give the checks of every
/// model to `boot_check.verify_queries` when the application starts. It runs
/// no query. It stops with a message that names the query and the column
/// when a query no longer fits the schema.
pub fn queries() -> List(boot_check.QueryCheck) {
  [
" <> join(checks, ",\n") <> "
  ]
}"
}

// --- Text ------------------------------------------------------------------

/// Returns a Gleam string literal of the text.
pub fn string_literal(text: String) -> String {
  let escaped =
    text
    |> replace("\\", "\\\\")
    |> replace("\"", "\\\"")
  "\"" <> escaped <> "\""
}

/// Joins words as a sentence does: `a`, `a and b`, `a, b and c`.
fn join_words(words: List(String)) -> String {
  let last = length(words) - 1
  index_map(words, fn(word, index) {
    case index {
      0 -> word
      _ if index == last -> " and " <> word
      _ -> ", " <> word
    }
  })
  |> concat
}
