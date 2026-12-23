//// The command `gleam run -m dream_model`: finds the model folders, reads
//// their SQL files, analyzes them against the database and writes one
//// Gleam module next to each folder. With `--check` it writes nothing and
//// lists every module that is missing or differs. With `--explain` it
//// shows the types and NULL decisions without formatting or writing files.
////
//// The enums and composite types that the models of a folder use get one
//// more module in that folder, `database_types.gleam`
//// (`dream_model/internal/generator/database_types`).
////
//// A generated module starts with a header line that names its folder. A
//// module whose folder holds no `.sql` file any more is stale: generation
//// removes it, and `--check` lists it. So is a `database_types.gleam` that
//// no model of its folder needs any more. The command never overwrites or
//// removes a file without the header line.
////
//// The settings are in the `[tools.dream_model]` table of the app's
//// `gleam.toml`:
////
//// - `database_url_variable`: the environment variable that holds the
////   database URL. The default is `DATABASE_URL`.
//// - `models`: the model folders, for example `["src/app/models/user"]`.
////   The default is every folder under `src` that holds a `.sql` file.

import dream_model/internal/analysis/nullability.{
  type Analyzer, close, connect, error_to_string,
}
import dream_model/internal/cli/explain.{format_explanations}
import dream_model/internal/generator/database_types.{
  type TypesModule, file_name, get_path, get_used_types, relations,
}
import dream_model/internal/generator/fingerprint.{compute}
import dream_model/internal/generator/model.{
  type Unit, Unit, get_fingerprint_tables, get_types_folder, validate_types,
}
import dream_model/internal/generator/name.{format_type_name}
import dream_model/internal/generator/query.{
  type Model, type Problem, type Query, Model, analyze, problem_to_string,
}
import dream_model/internal/generator/query_hint.{is_module_segment}
import filepath.{directory_name}
import gleam/bool.{guard, lazy_guard}
import gleam/dict.{type Dict, keys, new}
import gleam/int.{to_string}
import gleam/io.{print}
import gleam/list.{
  all, contains, filter, filter_map, flat_map, fold, index_map, last, map,
  reverse, sort, try_each, try_map, unique, zip,
}
import gleam/option.{type Option, None, Some, unwrap, values}
import gleam/result.{
  is_error, map_error, replace, replace_error, try, unwrap_error,
}
import gleam/string.{
  compare, concat, drop_end, drop_start, ends_with, split, starts_with,
}
import simplifile.{
  type FileError, Enoent, Enotdir, create_directory_all, delete, describe_error,
  get_files, is_file, read, read_directory, write,
}
import tom.{
  type GetError, type Toml, NotFound, WrongType, as_string, get_array,
  get_string, get_table, parse,
}

/// What the command prints, and its exit status.
pub type Outcome {
  Outcome(status: Int, output: String)
}

/// The settings of `[tools.dream_model]`.
pub type Config {
  Config(database_url_variable: String, models: Option(List(String)))
}

/// What the command does.
pub type Mode {
  /// Describe NULL decisions directly from the analyzed SQL.
  Explain
  /// Generate source, or compare it with the checked-in files.
  Modules(action: Action)
}

pub type Action {
  /// Write the modules.
  Generate
  /// Write nothing, and fail when a module is missing or differs.
  Check
}

/// A module that generation gives.
pub type Generated {
  Generated(
    /// The path of the Gleam file, for example `src/app/models/user.gleam`.
    path: String,
    text: String,
  )
}

/// The environment variable of the database URL when `gleam.toml` names
/// none.
pub const default_database_url_variable = "DATABASE_URL"

/// The program that formats the generated modules.
pub const gleam_program = "gleam"

const gleam_type_alias = "database_types"

/// Runs the command in the project folder `directory`, prints what it says
/// and ends the program with `halt` when the command failed.
/// `read_environment` reads an environment variable.
pub fn main(
  arguments: List(String),
  directory: String,
  read_environment: fn(String) -> Result(String, Nil),
  halt: fn(Int) -> Nil,
) -> Nil {
  let outcome = run(arguments, directory, read_environment)
  print(outcome.output)
  case outcome.status {
    0 -> Nil
    status -> halt(status)
  }
}

/// Runs the command in the project folder `directory`. `read_environment`
/// reads an environment variable.
pub fn run(
  arguments: List(String),
  directory: String,
  read_environment: fn(String) -> Result(String, Nil),
) -> Outcome {
  case execute(arguments, directory, read_environment) {
    Ok(output) -> Outcome(status: 0, output:)
    Error(output) -> Outcome(status: 1, output:)
  }
}

/// Returns the mode of the command line arguments.
pub fn parse_arguments(arguments: List(String)) -> Result(Mode, String) {
  case arguments {
    [] -> Ok(Modules(Generate))
    ["--check"] -> Ok(Modules(Check))
    ["--explain"] -> Ok(Explain)
    _ ->
      Error(
        "dream_model does not know the arguments '"
        <> string.join(arguments, " ")
        <> "'. Run `gleam run -m dream_model` to write the modules, `gleam run -m dream_model -- --check` to check them, or `gleam run -m dream_model -- --explain` to see why a value can be NULL.\n",
      )
  }
}

// --- Configuration ---------------------------------------------------------

/// Reads `[tools.dream_model]` of the project's `gleam.toml`.
pub fn load_config(directory: String) -> Result(Config, String) {
  let path = filepath.join(directory, "gleam.toml")
  use text <- try(
    read(path)
    |> map_error(format_config_read_error),
  )
  use toml <- try(
    parse(text)
    |> replace_error("dream_model cannot parse gleam.toml\n"),
  )
  let table = get_table(toml, ["tools", "dream_model"]) |> result.unwrap(new())
  use Nil <- try(validate_keys(table))
  use database_url_variable <- try(
    get_optional_setting(get_string(table, ["database_url_variable"]))
    |> result.map(unwrap(_, default_database_url_variable))
    |> replace_error(create_setting_error("database_url_variable", "a string")),
  )
  use models <- result.map(
    get_optional_setting(get_array(table, ["models"]))
    |> try(handle_option(_, strings))
    |> replace_error(create_setting_error("models", "a list of folders")),
  )
  Config(database_url_variable:, models:)
}

// --- Folders ---------------------------------------------------------------

/// Returns the model folders, relative to the project, sorted: the folders
/// of `models`, or every folder under `src` with a `.sql` file in it.
pub fn find_folders(
  directory: String,
  config: Config,
) -> Result(List(String), String) {
  use folders <- try(case config.models {
    Some(models) -> validate_model_folders(directory, models)
    None -> find_source_folders(directory)
  })
  let refused = filter(folders, is_invalid_folder)
  let types_named = filter(folders, has_type_alias)
  get_accepted_folders(refused, types_named, folders)
}

/// Returns the module path of a model folder: the folder without `src/`.
pub fn get_folder_module(folder: String) -> Result(String, Nil) {
  case folder {
    "src/" <> module -> validate_module_path(module)
    _ -> Error(Nil)
  }
}

/// The format folder of an earlier run is removed first. A folder that
/// does not exist is fine.
pub fn validate_removal(
  removed: Result(Nil, FileError),
) -> Result(Nil, String) {
  case removed {
    Ok(Nil) | Error(Enoent) | Error(Enotdir) -> Ok(Nil)
    Error(error) ->
      Error(
        "dream_model cannot remove build/dream_model/format: "
        <> describe_error(error)
        <> "\n",
      )
  }
}

@external(erlang, "dream_model_ffi", "run")
fn run_program(
  program: String,
  arguments: List(String),
  directory: String,
) -> Result(#(Int, String), Nil)

fn execute(
  arguments: List(String),
  directory: String,
  read_environment: fn(String) -> Result(String, Nil),
) -> Result(String, String) {
  use mode <- try(parse_arguments(arguments))
  use config <- try(load_config(directory))
  use folders <- try(find_folders(directory, config))
  case mode {
    Explain -> explain_sql(directory, folders, config, read_environment)
    Modules(action) ->
      process_modules(directory, folders, config, read_environment, action)
  }
}

fn explain_sql(directory, folders, config, read_environment) {
  use <- guard(folders == [], Ok("No SQL files found. No files written.\n"))
  use analyzer <- try(connect_models(config, read_environment))
  let result = load_model_queries(analyzer, directory, folders)
  close(analyzer)
  use #(units, _) <- result.map(result)
  format_explanations(units)
}

fn process_modules(directory, folders, config, read_environment, mode) {
  use stale <- try(find_stale_modules(directory))
  use <- guard(
    when: folders == [] && stale == [],
    return: Ok(
      "dream_model found no folder with .sql files under src; there is nothing to generate.\n",
    ),
  )
  // lazy_guard takes a zero-argument fallback. Finish only when there are no models.
  use <- lazy_guard(when: folders == [], return: fn() {
    finish(mode, directory, [], stale)
  })
  use analyzer <- try(connect_models(config, read_environment))
  let generated = generate(analyzer, directory, folders)
  close(analyzer)
  use #(modules, notes) <- try(generated)
  let paths = map(modules, get_module_path)
  let stale = filter(stale, is_obsolete_path(_, paths))
  use output <- result.map(finish(mode, directory, modules, stale))
  concat(map(notes, format_note)) <> output
}

fn validate_keys(table: Dict(String, Toml)) -> Result(Nil, String) {
  let unknown =
    keys(table)
    |> filter(is_unknown_key)
    |> sort(compare)
  case unknown {
    [] -> Ok(Nil)
    _ ->
      Error(
        "dream_model does not know the settings "
        <> string.join(unknown, ", ")
        <> " in [tools.dream_model] of gleam.toml; the settings are database_url_variable and models\n",
      )
  }
}

fn create_setting_error(key: String, expected: String) -> String {
  "the setting "
  <> key
  <> " in [tools.dream_model] of gleam.toml must be "
  <> expected
  <> "\n"
}

/// A missing setting is `None`; a setting of another type is an error.
fn get_optional_setting(found: Result(a, GetError)) -> Result(Option(a), Nil) {
  case found {
    Ok(value) -> Ok(Some(value))
    Error(NotFound(_)) -> Ok(None)
    Error(WrongType(..)) -> Error(Nil)
  }
}

fn handle_option(
  value: Option(a),
  convert: fn(a) -> Result(b, Nil),
) -> Result(Option(b), Nil) {
  case value {
    Some(value) -> convert(value) |> result.map(Some)
    None -> Ok(None)
  }
}

fn strings(items: List(Toml)) -> Result(List(String), Nil) {
  try_map(items, parse_string)
}

fn find_source_folders(directory: String) -> Result(List(String), String) {
  use files <- result.map(load_source_files(directory))
  filter(files, ends_with(_, ".sql"))
  |> map(get_parent_folder)
  |> unique
}

/// Every file under `src`, as a path relative to the project, for example
/// `src/app/models/user.gleam`.
fn load_source_files(directory: String) -> Result(List(String), String) {
  let source = filepath.join(directory, "src")
  use files <- result.map(
    get_files(in: source)
    |> map_error(format_source_error),
  )
  map(files, format_source_path(_, source))
}

/// The generated modules that can be stale: each `.gleam` file under
/// `src` that starts with the header line of a model module and whose
/// folder holds no `.sql` file, and each module of database types. A
/// module of database types that this run writes again is not stale.
fn find_stale_modules(directory: String) -> Result(List(String), String) {
  use files <- result.map(load_source_files(directory))
  filter(files, is_stale_module(_, directory))
  |> sort(compare)
}

fn is_types_module(directory: String, file: String) -> Bool {
  ends_with(file, "/" <> file_name) && has_header(directory, file)
}

/// Returns the header line that the generated module at `path` starts
/// with.
fn get_header_of(path: String) -> String {
  case ends_with(path, "/" <> file_name) {
    True -> database_types.format_header_line(directory_name(path))
    False -> model.format_header_line(drop_end(path, string.length(".gleam")))
  }
}

fn has_header(directory: String, path: String) -> Bool {
  read(filepath.join(directory, path))
  |> result.map(starts_with(_, get_header_of(path) <> "\n"))
  |> result.unwrap(False)
}

fn validate_model_folders(
  directory: String,
  models: List(String),
) -> Result(List(String), String) {
  let missing = filter(models, validate_sql_folder(_, directory))
  case missing {
    [] -> Ok(models)
    _ ->
      Error(
        "these folders of models in gleam.toml hold no .sql file: "
        <> string.join(missing, ", ")
        <> "\n",
      )
  }
}

fn load_sql_files(
  directory: String,
  folder: String,
) -> Result(List(String), Nil) {
  read_directory(filepath.join(directory, folder))
  |> replace_error(Nil)
  |> result.map(sort_sql_files)
}

fn validate_module_path(module: String) -> Result(String, Nil) {
  case all(split(module, "/"), is_module_segment) {
    True -> Ok(module)
    False -> Error(Nil)
  }
}

// --- Generation ------------------------------------------------------------

fn load_model_queries(
  analyzer: Analyzer,
  directory: String,
  folders: List(String),
) -> Result(#(List(Unit), Analyzer), String) {
  let #(units, problems, analyzer) =
    // fold supplies the accumulator and folder. Resolve every path from the same directory.
    fold(folders, #([], [], analyzer), fn(state, folder) {
      build_next_folder(state, folder, directory)
    })
  let units = reverse(units)
  use Nil <- try(validate_problems(problems))
  use Nil <- try(validate_problems(validate_types(units)))
  Ok(#(units, analyzer))
}

fn generate(
  analyzer: Analyzer,
  directory: String,
  folders: List(String),
) -> Result(#(List(Generated), List(String)), String) {
  use #(units, analyzer) <- try(load_model_queries(analyzer, directory, folders))
  use texts <- try(format_units(analyzer, units))
  use #(types, notes) <- try(format_types(analyzer, units))
  list.append(texts, types)
  |> sort(compare_module_paths)
  |> format(directory, _)
  |> result.map(add_notes(_, notes))
}

/// Renders the module of database types of each folder of models whose
/// models use an enum or a composite type, with the notes of the modules.
fn format_types(
  analyzer: Analyzer,
  units: List(Unit),
) -> Result(#(List(Generated), List(String)), String) {
  let folders =
    map(units, get_unit_types_folder)
    |> unique
  use rendered <- result.map(
    try_map(folders, format_folder_types(_, units, analyzer)),
  )
  let modules = values(rendered)
  #(map(modules, create_generated_module), flat_map(modules, get_module_notes))
}

fn build_folder_model(
  analyzer: Analyzer,
  directory: String,
  folder: String,
) -> #(Unit, List(Problem), Analyzer) {
  let module = get_folder_module(folder) |> result.unwrap(folder)
  let folder_name = split(module, "/") |> last |> result.unwrap("")
  let model_info = Model(module:, type_name: format_type_name(folder_name))
  let files = load_sql_files(directory, folder) |> result.unwrap([])
  let #(queries, problems, analyzer) =
    // fold supplies only the accumulator and file. Each query belongs to the current model.
    fold(files, #([], [], analyzer), fn(state, file) {
      build_next_query(state, file, folder, model_info, directory)
    })
  #(
    Unit(model: model_info, folder:, queries: reverse(queries)),
    problems,
    analyzer,
  )
}

fn build_file_model(
  analyzer: Analyzer,
  model_info: Model,
  directory: String,
  path: String,
) -> #(Result(Query, List(Problem)), Analyzer) {
  case read(filepath.join(directory, path)) {
    Ok(sql) -> analyze(analyzer, model_info, path, sql)
    Error(error) -> #(
      Error([
        query.Problem(
          file: path,
          line: 1,
          message: "cannot read the file: " <> describe_error(error),
        ),
      ]),
      analyzer,
    )
  }
}

fn validate_problems(problems: List(Problem)) -> Result(Nil, String) {
  case problems {
    [] -> Ok(Nil)
    _ ->
      Error(
        map(problems, format_problem_line)
        |> concat
        <> "dream_model wrote nothing: "
        <> to_string(list.length(problems))
        <> " problem(s).\n",
      )
  }
}

fn format_units(
  analyzer: Analyzer,
  units: List(Unit),
) -> Result(List(Generated), String) {
  try_map(units, format_unit(_, analyzer))
}

// --- Formatting ------------------------------------------------------------

/// Formats the modules with `gleam format`, in a folder under `build`.
fn format(
  directory: String,
  modules: List(Generated),
) -> Result(List(Generated), String) {
  let work = filepath.join(directory, "build/dream_model/format")
  use Nil <- try(validate_removal(delete(work)))
  let files = index_map(modules, create_temporary_path)
  use Nil <- try(
    create_directory_all(work)
    |> try(save_unformatted_modules(_, files, modules, directory))
    |> map_error(format_staging_error),
  )
  use #(status, output) <- try(
    run_program(gleam_program, ["format", ..files], directory)
    |> replace_error(
      "dream_model needs the gleam program on the PATH to format the modules\n",
    ),
  )
  use <- guard(
    when: status != 0,
    return: Error("gleam format refused a generated module:\n" <> output),
  )
  zip(files, modules)
  |> try_map(load_formatted_module(_, directory))
}

// --- Writing and checking --------------------------------------------------

fn finish(
  mode: Action,
  directory: String,
  modules: List(Generated),
  stale: List(String),
) -> Result(String, String) {
  case mode {
    Generate -> save_modules(directory, modules, stale)
    Check -> validate_modules(directory, modules, stale)
  }
}

fn save_modules(
  directory: String,
  modules: List(Generated),
  stale: List(String),
) -> Result(String, String) {
  use Nil <- try(validate_file_ownership(directory, modules))
  use written <- try(
    try_map(modules, save_module(directory, _))
    |> result.map(concat),
  )
  use removed <- result.map(try_map(stale, delete_stale_module(_, directory)))
  written <> concat(removed)
}

/// Refuses to write over a file that dream_model did not write: one that
/// does not start with the header line of its folder.
fn validate_file_ownership(
  directory: String,
  modules: List(Generated),
) -> Result(Nil, String) {
  let foreign = filter(modules, is_foreign_file(_, directory))
  case foreign {
    [] -> Ok(Nil)
    _ ->
      Error(
        map(foreign, format_overwrite_refusal)
        |> concat
        <> "dream_model wrote nothing.\n",
      )
  }
}

fn save_module(directory: String, module: Generated) -> Result(String, String) {
  {
    let path = filepath.join(directory, module.path)
    let unchanged = read(path) == Ok(module.text)
    use Nil <- result.map(
      write(path, module.text)
      |> map_error(format_write_error(_, module)),
    )
    case unchanged {
      True -> "unchanged " <> module.path <> "\n"
      False -> "wrote " <> module.path <> "\n"
    }
  }
}

fn validate_modules(
  directory: String,
  modules: List(Generated),
  stale: List(String),
) -> Result(String, String) {
  let differing =
    filter_map(modules, validate_generated_module(_, directory))
    |> list.append(map(stale, format_stale_path))
  case differing {
    [] ->
      Ok(
        "every model module matches its .sql files ("
        <> to_string(list.length(modules))
        <> " modules)\n",
      )
    _ ->
      Error(
        concat(differing)
        <> "Run `gleam run -m dream_model` to write the modules again.\n",
      )
  }
}

fn format_config_read_error(error) {
  "dream_model cannot read gleam.toml: " <> describe_error(error) <> "\n"
}

fn is_invalid_folder(folder) -> Bool {
  is_error(get_folder_module(folder))
}

fn has_type_alias(folder) -> Bool {
  last(split(folder, "/")) == Ok(gleam_type_alias)
}

fn format_database_error(error) {
  "dream_model cannot use the database: " <> error_to_string(error) <> "\n"
}

fn get_module_path(module: Generated) {
  module.path
}

fn is_obsolete_path(path, paths) -> Bool {
  !contains(paths, path)
}

fn format_note(note) {
  "note: " <> note <> "\n"
}

fn is_unknown_key(key) -> Bool {
  !contains(["database_url_variable", "models"], key)
}

fn parse_string(item) {
  as_string(item) |> replace_error(Nil)
}

fn get_parent_folder(file) {
  let folder = directory_name(file)
  case folder {
    "src/" <> _ -> folder
    _ -> "src"
  }
}

fn format_source_error(error) {
  "dream_model cannot read the src folder: " <> describe_error(error) <> "\n"
}

fn format_source_path(file, source) {
  "src/" <> drop_start(file, string.length(source) + 1)
}

fn is_stale_module(file, directory) -> Bool {
  let folder = drop_end(file, string.length(".gleam"))
  let is_model = is_empty_model(file, directory, folder)
  is_model || is_types_module(directory, file)
}

fn validate_sql_folder(folder, directory) {
  load_sql_files(directory, folder) |> result.unwrap([]) == []
}

fn sort_sql_files(entries) {
  filter(entries, ends_with(_, ".sql"))
  |> sort(compare)
}

fn build_next_folder(
  state: #(List(Unit), List(Problem), Analyzer),
  folder,
  directory,
) {
  let #(units, problems, analyzer) = state
  let #(unit, found, analyzer) = build_folder_model(analyzer, directory, folder)
  #([unit, ..units], list.append(problems, found), analyzer)
}

fn add_notes(modules, notes) {
  #(modules, notes)
}

fn is_types_folder(unit: Unit, folder) -> Bool {
  get_types_folder(unit.folder) == folder
}

fn format_problems(problems) {
  validate_problems(problems) |> unwrap_error("")
}

fn format_folder_types(folder, units, analyzer) {
  let own = filter(units, is_types_folder(_, folder))
  let prefix =
    "dream_model cannot read the schema fingerprint of "
    <> get_path(folder)
    <> ": "
  let types = get_used_types(own)
  use <- guard(types == [], Ok(None))
  use hash <- try(
    compute(analyzer, relations(own), database_types.get_fingerprint_types(own))
    |> map_error(error_to_string)
    |> map_error(string.append(prefix, _))
    |> map_error(string.append(_, "\n")),
  )
  database_types.render(folder, own, types, hash)
  |> result.map(Some)
  |> map_error(format_problems)
}

fn get_module_notes(module: TypesModule) {
  module.notes
}

fn build_next_query(
  state: #(List(Query), List(Problem), Analyzer),
  file,
  folder,
  model_info,
  directory,
) {
  let #(queries, problems, analyzer) = state
  let path = folder <> "/" <> file
  let #(described, analyzer) =
    build_file_model(analyzer, model_info, directory, path)
  case described {
    Ok(found) -> #([found, ..queries], problems, analyzer)
    Error(found) -> #(queries, list.append(problems, found), analyzer)
  }
}

fn format_problem_line(problem) {
  problem_to_string(problem) <> "\n"
}

fn format_unit(unit: Unit, analyzer) {
  let prefix =
    "dream_model cannot read the schema fingerprint of " <> unit.folder <> ": "
  use hash <- try(
    compute(
      analyzer,
      get_fingerprint_tables(unit),
      model.get_fingerprint_types(unit),
    )
    |> map_error(error_to_string)
    |> map_error(string.append(prefix, _))
    |> map_error(string.append(_, "\n")),
  )
  model.render(unit, hash)
  |> result.map(Generated(unit.folder <> ".gleam", _))
  |> map_error(format_problems)
}

fn create_temporary_path(_, index) {
  "build/dream_model/format/module_" <> to_string(index) <> ".gleam"
}

fn save_unformatted_module(pair: #(String, Generated), directory) {
  write(filepath.join(directory, pair.0), { pair.1 }.text)
}

fn save_unformatted_modules(_, files, modules, directory) {
  zip(files, modules)
  |> try_each(save_unformatted_module(_, directory))
}

fn format_staging_error(error) {
  "dream_model cannot write to build/dream_model: "
  <> describe_error(error)
  <> "\n"
}

fn set_generated_text(text, pair: #(String, Generated)) {
  Generated(..pair.1, text:)
}

fn load_formatted_module(pair: #(String, Generated), directory) {
  read(filepath.join(directory, pair.0))
  |> result.map(set_generated_text(_, pair))
  |> map_error(describe_error)
}

fn format_delete_error(error, path) {
  "dream_model cannot remove " <> path <> ": " <> describe_error(error) <> "\n"
}

fn delete_stale_module(path, directory) {
  delete(filepath.join(directory, path))
  |> replace("removed " <> path <> "\n")
  |> map_error(format_delete_error(_, path))
}

fn is_foreign_file(module: Generated, directory) -> Bool {
  is_file(filepath.join(directory, module.path)) == Ok(True)
  && !has_header(directory, module.path)
}

fn format_overwrite_refusal(module: Generated) {
  "dream_model will not overwrite "
  <> module.path
  <> ": the file does not start with the line '"
  <> get_header_of(module.path)
  <> "', so dream_model did not write it; move the file, and run the command again\n"
}

fn format_write_error(error, module: Generated) {
  "dream_model cannot write "
  <> module.path
  <> ": "
  <> describe_error(error)
  <> "\n"
}

fn validate_generated_module(module: Generated, directory) {
  case read(filepath.join(directory, module.path)) {
    Ok(text) if text == module.text -> Error(Nil)
    Ok(_) -> Ok("differs " <> module.path <> "\n")
    Error(Enoent) -> Ok("missing " <> module.path <> "\n")
    Error(reason) ->
      Ok(
        "cannot read " <> module.path <> ": " <> describe_error(reason) <> "\n",
      )
  }
}

fn format_stale_path(path) {
  "stale " <> path <> "\n"
}

fn get_accepted_folders(
  refused: List(String),
  types_named: List(String),
  folders: List(String),
) -> Result(List(String), String) {
  case refused, types_named {
    [], [] -> Ok(sort(folders, compare))
    [], _ ->
      Error(
        "these model folders have the name database_types, which dream_model gives the module of the database types of their folder: "
        <> string.join(types_named, ", ")
        <> "; rename each folder\n",
      )
    _, _ ->
      Error(
        "these model folders are not Gleam module paths under src: "
        <> string.join(refused, ", ")
        <> "; each folder name must be in snake case, for example src/app/models/user\n",
      )
  }
}

fn has_stale_source(file: String, directory: String) -> Bool {
  ends_with(file, ".gleam") && has_header(directory, file)
}

fn is_empty_model(file: String, directory: String, folder: String) -> Bool {
  has_stale_source(file, directory)
  && load_sql_files(directory, folder) |> result.unwrap([]) == []
}

fn compare_module_paths(first: Generated, second: Generated) {
  compare(first.path, second.path)
}

fn get_unit_types_folder(unit: Unit) {
  get_types_folder(unit.folder)
}

fn create_generated_module(module: TypesModule) {
  Generated(module.path, module.text)
}

fn connect_models(config: Config, read_environment) {
  use url <- try(
    read_environment(config.database_url_variable)
    |> replace_error(
      "dream_model needs the URL of the database in the environment variable "
      <> config.database_url_variable
      <> ", for example postgresql://user:password@localhost:5432/app\n",
    ),
  )
  connect(url) |> map_error(format_database_error)
}
