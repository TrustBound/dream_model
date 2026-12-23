//// Turns one model `.sql` file into the description of its generated
//// function: the Gleam types of its result columns and parameters, what it
//// returns, its argument names and the errors it maps.
////
//// Every refusal is a `Problem` that names the file and the line.

import dream_errors.{type Error}
import dream_model/decision.{
  type Column, type ColumnReason, type HintError, type Parameter,
  type ParameterReason, type TableColumn, NotNullHint,
}
import dream_model/internal/analysis/nullability.{
  type Analysis, type AnalysisError, type Analyzer, type Source, HintsRefused,
  TreeFailed, catalog_connection, error_to_string, hint_error_to_string,
}
import dream_model/internal/generator/gleam_type.{type GleamType, type Types}
import dream_model/internal/generator/name
import dream_model/internal/generator/query_hint.{
  type NamedLine, type QueryHints, type Returns, type TypeName, type UniqueHint,
  LocalType, ReturnsHint, ReturnsMany, ReturnsNone, parse, returns_to_string,
}
import dream_model/internal/nullability/hint.{parse_hints}
import dream_model/internal/postgres/tree.{QueryFailed}
import dream_postgres/codec.{array}
import dream_postgres/error.{
  type PostgresError, type ServerError, format_error, get_server_error,
}
import dream_postgres/query.{all, named, parameter, query}
import dream_postgres/row.{type Row, column, row, single}
import gleam/int.{to_string}
import gleam/list.{
  any, append, drop, filter, filter_map, find, flatten, index_map, last, length,
  reverse, take, take_while, zip,
}
import gleam/option.{type Option, None, Some, lazy_unwrap}
import gleam/result.{map_error, partition, replace, replace_error, try}
import gleam/string.{
  drop_end, ends_with, join, slice, split, starts_with, trim, trim_end,
  trim_start,
}

/// A refusal, at a line of a file.
pub type Problem {
  Problem(file: String, line: Int, message: String)
}

/// A result column of the generated code.
pub type Field {
  Field(
    /// The Gleam name, for example `created_at`.
    name: String,
    /// The name of the column in the result.
    column: String,
    gleam_type: GleamType,
    /// True when the column can be NULL: the field is `Option`.
    optional: Bool,
    /// True when a `-- not null:` hint promised the column is never NULL:
    /// the codec refuses a NULL on each row.
    promised: Bool,
    /// True when a `-- not null elements:` hint promised the elements of
    /// this array column are never NULL: the field is `List(T)`, and the
    /// codec refuses a NULL element on each row.
    elements_promised: Bool,
  )
}

/// A parameter of the generated function.
pub type Argument {
  Argument(
    name: String,
    gleam_type: GleamType,
    optional: Bool,
    /// True when a `-- nullable elements:` hint names this array
    /// parameter: its elements are `Option`.
    nullable_elements: Bool,
  )
}

/// What one row gives.
pub type Output {
  /// The statement returns no columns (`returns: none`).
  NoOutput
  /// The value of the only result column.
  ValueOutput(field: Field)
  /// A record of the result columns. `line` is the line of the returns
  /// hint, or of the statement when there is no hint.
  RecordOutput(type_name: TypeName, fields: List(Field), line: Int)
}

/// The generated function of one SQL file.
pub type Query {
  Query(
    /// The path of the SQL file, for example `src/app/models/user/find.sql`.
    file: String,
    function: String,
    /// The SQL that the function runs: the file without the comment lines
    /// at its top.
    sql: String,
    returns: Returns,
    output: Output,
    /// The facts behind each field and argument, in SQL order.
    column_reasons: List(#(ColumnReason, Option(Source))),
    parameter_reasons: List(ParameterReason),
    arguments: List(Argument),
    /// The names of the unique constraints and indexes whose violation
    /// gives `dream_errors.Conflict`.
    unique: List(String),
    /// The relations whose catalog facts the analysis read.
    relations: List(String),
    /// The enums, composite types, ranges and multiranges that the
    /// statement uses, also only in a cast, such as `$1::mood`, for the
    /// schema fingerprint: see `gleam_type.fingerprint_types`.
    types: List(String),
  )
}

/// The model that a SQL file belongs to.
pub type Model {
  Model(
    /// The module path, for example `app/models/user`.
    module: String,
    /// The type name of a record with no type name in its hint, for example
    /// `User`.
    type_name: String,
  )
}

/// Names that a parameter cannot take, because the generated function
/// uses them: its connection.
pub const reserved_argument_names = ["connection"]

/// The modules that generated code can name before a function or a codec,
/// as in `codec.int`. Gleam reads `codec.int` as a field of a variable
/// `codec` when that variable is a record with such a field, so a parameter
/// or a field of a composite type cannot take one of these names. A
/// variable of each other type is safe: Gleam then reads the module.
pub const module_names = ["codec", "database_types", "query", "row"]

const unique_sql =
  "with recursive named as (
  select i.indexrelid as oid
  from pg_catalog.pg_index i
  join pg_catalog.pg_class c on c.oid = i.indexrelid
  where i.indisunique and c.relname = $2
    and i.indrelid = any($1::pg_catalog.text[]::pg_catalog.regclass[])
), family(oid) as (
  select oid from named
  union
  select h.inhrelid from pg_catalog.pg_inherits h
  join family f on h.inhparent = f.oid
)
select c.relname from family f
join pg_catalog.pg_class c on c.oid = f.oid
order by c.relname"

/// The objects that have the name of a unique hint: `hinted` rows describe
/// the unique indexes of the written tables with that name, `other` rows
/// every other index or constraint with that name in any schema. A
/// constraint that a hinted index (or an index of a partition or child
/// table of it) backs is not an other object.
const same_name_sql =
  "with recursive named as (
  select i.indexrelid as oid
  from pg_catalog.pg_index i
  join pg_catalog.pg_class c on c.oid = i.indexrelid
  where i.indisunique and c.relname = $2
    and i.indrelid = any($1::pg_catalog.text[]::pg_catalog.regclass[])
), family(oid) as (
  select oid from named
  union
  select h.inhrelid from pg_catalog.pg_inherits h
  join family f on h.inhparent = f.oid
), indexes as (
  select c.oid, c.relname,
    'the unique index ' || pg_catalog.quote_ident(n.nspname) || '.'
      || pg_catalog.quote_ident(c.relname) || ' on '
      || pg_catalog.quote_ident(tn.nspname) || '.'
      || pg_catalog.quote_ident(t.relname) as description
  from pg_catalog.pg_index i
  join pg_catalog.pg_class c on c.oid = i.indexrelid
  join pg_catalog.pg_namespace n on n.oid = c.relnamespace
  join pg_catalog.pg_class t on t.oid = i.indrelid
  join pg_catalog.pg_namespace tn on tn.oid = t.relnamespace
  where c.relname = $2
)
select 'hinted', description from indexes
where oid in (select oid from named)
union all
select 'other', pg_catalog.replace(description, 'the unique index', 'the index')
from indexes
where oid not in (select oid from family)
  and not exists (
    select from pg_catalog.pg_constraint k
    where k.conindid = indexes.oid and k.conname = indexes.relname
      and k.contype in ('p', 'u', 'x')
  )
union all
select 'other',
  case k.contype
    when 'c' then 'the check constraint '
    when 'f' then 'the foreign key '
    when 'p' then 'the primary key '
    when 'u' then 'the unique constraint '
    when 'x' then 'the exclusion constraint '
    when 'n' then 'the not-null constraint '
    when 't' then 'the constraint trigger '
    else 'the constraint '
  end
  || pg_catalog.quote_ident(k.conname) || ' on '
  || case when k.conrelid <> 0
    then pg_catalog.quote_ident(tn.nspname) || '.'
      || pg_catalog.quote_ident(t.relname)
    else 'the domain ' || pg_catalog.quote_ident(yn.nspname) || '.'
      || pg_catalog.quote_ident(y.typname)
  end
from pg_catalog.pg_constraint k
left join pg_catalog.pg_class t on t.oid = k.conrelid
left join pg_catalog.pg_namespace tn on tn.oid = t.relnamespace
left join pg_catalog.pg_type y on y.oid = k.contypid
left join pg_catalog.pg_namespace yn on yn.oid = y.typnamespace
where k.conname = $2
  and not (k.contype in ('p', 'u') and k.conindid in (select oid from family))
order by 1, 2"

type Context {
  Context(
    model: Model,
    file: String,
    sql: String,
    statement_line: Int,
    hints: QueryHints,
  )
}

// --- Columns ---------------------------------------------------------------

/// A column with its Gleam type, before its name is checked.
type TypedColumn {
  TypedColumn(column: Column, gleam_type: GleamType, elements_promised: Bool)
}

// --- The `-- not null elements:` hint ---------------------------------------

/// The table columns with a name, of the relations that a query reads.
const relation_column_sql =
  "select pg_catalog.quote_ident(n.nspname) || '.' || pg_catalog.quote_ident(c.relname)
  || '.' || pg_catalog.quote_ident(a.attname)
from pg_catalog.pg_attribute a
join pg_catalog.pg_class c on c.oid = a.attrelid
join pg_catalog.pg_namespace n on n.oid = c.relnamespace
where a.attrelid = any($1::pg_catalog.text[]::pg_catalog.regclass[])
  and a.attname = $2 and a.attnum > 0 and not a.attisdropped
order by 1"

/// Returns the text of a problem: `file:line: message`.
pub fn problem_to_string(problem: Problem) -> String {
  problem.file <> ":" <> to_string(problem.line) <> ": " <> problem.message
}

/// Describes the generated function of one SQL file. Returns the analyzer
/// to use next, also after a refusal.
pub fn analyze(
  analyzer: Analyzer,
  model: Model,
  file: String,
  sql: String,
) -> #(Result(Query, List(Problem)), Analyzer) {
  let statement = trim_leading_comments(sql)
  let statement_line = statement.0
  let hinted =
    parse(sql)
    |> map_error(list.map(_, create_hint_diagnostic(_, file)))
  let function =
    get_function_name(file)
    |> replace_error(create_query_problem(
      1,
      "the file name does not give a Gleam function name; name the file in snake case, for example find_by_email.sql",
      file,
    ))
  case hinted, function {
    Ok(hints), Ok(function) ->
      build_statement(
        analyzer,
        Context(model:, file:, sql:, statement_line:, hints:),
        function,
        statement.1,
      )
    _, _ -> #(
      Error(append(get_error_list(hinted), get_error_list(function))),
      analyzer,
    )
  }
}

// --- Names and text --------------------------------------------------------

/// Returns the function name of a SQL file path: its file name without
/// `.sql`, in snake case.
pub fn get_function_name(file: String) -> Result(String, Nil) {
  split(file, "/")
  |> last
  |> result.map(drop_end(_, 4))
  |> try(name.format_value_name)
}

/// Returns the line number of the first line after the comment and blank
/// lines at the top, and the SQL from that line, without trailing
/// whitespace.
pub fn trim_leading_comments(sql: String) -> #(Int, String) {
  let lines = split(sql, "\n")
  let skipped =
    take_while(lines, is_comment_line)
    |> length
  #(
    skipped + 1,
    drop(lines, skipped)
      |> join("\n")
      |> trim_end,
  )
}

pub fn get_query_relations(found: Query) {
  found.relations
}

pub fn get_argument_name(argument: Argument) -> String {
  argument.name
}

fn is_reserved_argument_name(argument_name: String) -> Bool {
  list.contains(reserved_argument_names, argument_name)
}

fn is_module_shadowed(value_name: String, gleam_type: GleamType) -> Bool {
  case gleam_type {
    gleam_type.CompositeType(..) -> list.contains(module_names, value_name)
    _ -> False
  }
}

fn get_error_list(found: Result(a, List(Problem))) -> List(Problem) {
  case found {
    Ok(_) -> []
    Error(problems) -> problems
  }
}

fn build_statement(
  analyzer: Analyzer,
  context: Context,
  function: String,
  statement: String,
) -> #(Result(Query, List(Problem)), Analyzer) {
  case nullability.analyze(analyzer, context.sql) {
    Error(error) -> #(Error(get_analysis_problems(context, error)), analyzer)
    Ok(#(analysis, analyzer)) -> #(
      describe(analyzer, context, function, statement, analysis),
      analyzer,
    )
  }
}

fn describe(
  analyzer: Analyzer,
  context: Context,
  function: String,
  statement: String,
  analysis: Analysis,
) -> Result(Query, List(Problem)) {
  let oids =
    flatten([
      list.map(analysis.columns, get_column_oid),
      list.map(analysis.parameters, get_parameter_oid),
      analysis.types,
    ])
  use types <- try(
    gleam_type.load(analyzer, oids)
    |> map_error(create_database_problems(_, context)),
  )
  let columns =
    find_columns(context, types, analysis.columns)
    |> try(set_element_promise(analyzer, context, analysis.relations, _))
  let arguments = find_arguments(context, types, analysis.parameters)
  let unique = find_unique(analyzer, context, analysis.written_relations)
  use #(columns, arguments, unique) <- try(join_three_results(
    columns,
    arguments,
    unique,
  ))
  use #(returns, output) <- result.map(build_output(context, columns))
  Query(
    file: context.file,
    function:,
    sql: statement,
    column_reasons: list.zip(
      list.map(analysis.columns, get_column_reason),
      analysis.sources,
    ),
    parameter_reasons: list.map(analysis.parameters, get_parameter_reason),
    returns:,
    output:,
    arguments:,
    unique:,
    relations: analysis.relations,
    types: gleam_type.get_fingerprint_types(types, oids),
  )
}

fn join_three_results(
  first: Result(a, List(Problem)),
  second: Result(b, List(Problem)),
  third: Result(c, List(Problem)),
) -> Result(#(a, b, c), List(Problem)) {
  case first, second, third {
    Ok(first), Ok(second), Ok(third) -> Ok(#(first, second, third))
    _, _, _ ->
      Error(
        flatten([
          get_error_list(first),
          get_error_list(second),
          get_error_list(third),
        ]),
      )
  }
}

// --- Problems of the analysis ----------------------------------------------

fn get_analysis_problems(
  context: Context,
  error: AnalysisError,
) -> List(Problem) {
  case error {
    TreeFailed(QueryFailed(failure)) ->
      get_refused_statement_problems(context, failure, error)
    HintsRefused(errors) -> list.map(errors, create_hint_problem(_, context))
    _ -> [database_problem(context, error)]
  }
}

fn database_problem(context: Context, error: AnalysisError) -> Problem {
  Problem(
    file: context.file,
    line: context.statement_line,
    message: error_to_string(error),
  )
}

/// The problem of a statement that PostgreSQL refused, at the line of
/// the position it gave, or the problem of a failed connection.
fn get_refused_statement_problems(
  context: Context,
  failure: Error(PostgresError),
  error: AnalysisError,
) -> List(Problem) {
  [
    get_server_error(failure)
    |> option.map(refused_statement_problem(context, _))
    // lazy_unwrap takes a zero-argument fallback. Keep the database error when the server gives no position.
    |> lazy_unwrap(fn() { database_problem(context, error) }),
  ]
}

fn refused_statement_problem(
  context: Context,
  refused: ServerError,
) -> Problem {
  Problem(
    file: context.file,
    line: refused.position
      |> option.map(get_line_at_position(context, _))
      |> option.unwrap(context.statement_line),
    message: "PostgreSQL refused the statement: " <> refused.message,
  )
}

/// The line of a character position (from 1) in the statement.
fn get_line_at_position(context: Context, position: Int) -> Int {
  slice(context.sql, 0, position - 1)
  |> split("\n")
  |> length
}

fn format_hint_error_line(context: Context, error: HintError) -> Int {
  find(context.hints.column_names, has_hint_name(_, error))
  |> result.map(get_hint_line)
  |> result.unwrap(context.statement_line)
}

fn find_columns(
  context: Context,
  types: Types,
  columns: List(Column),
) -> Result(List(TypedColumn), List(Problem)) {
  list.map(columns, find_column(_, types, context))
  |> join_results
}

fn join_results(
  found: List(Result(a, Problem)),
) -> Result(List(a), List(Problem)) {
  case partition(found) {
    #(values, []) -> Ok(reverse(values))
    #(_, problems) -> Error(reverse(problems))
  }
}

fn build_output(
  context: Context,
  columns: List(TypedColumn),
) -> Result(#(Returns, Output), List(Problem)) {
  let local = LocalType(context.model.type_name)
  build_query_output(context, columns, local)
}

fn get_column_list(columns: List(TypedColumn)) -> String {
  list.map(columns, get_column_name)
  |> join(", ")
}

fn get_record_output(
  context: Context,
  returns: Returns,
  type_name: TypeName,
  columns: List(TypedColumn),
  line: Int,
) -> Result(#(Returns, Output), List(Problem)) {
  use fields <- try(
    // index_map supplies a column and index. Diagnostics need the file and source line.
    index_map(columns, fn(typed, index) {
      create_field(typed, index, context, line)
    })
    |> join_results,
  )
  use Nil <- result.map(validate_duplicate_fields(context, fields, line))
  #(returns, RecordOutput(type_name:, fields:, line:))
}

fn set_field_name(
  context: Context,
  typed: TypedColumn,
  position: Int,
  line: Int,
) -> Result(Field, Problem) {
  let column = typed.column.name
  use field_name <- try(
    name.format_value_name(column)
    |> replace_error(Problem(
      file: context.file,
      line:,
      message: "result column "
        <> to_string(position)
        <> " ('"
        <> column
        <> "') has no Gleam name; name it with AS in the SQL, for example AS total",
    )),
  )
  case is_module_shadowed(field_name, typed.gleam_type) {
    True ->
      Error(Problem(
        file: context.file,
        line:,
        message: "the result column '"
          <> column
          <> "' gives the field name '"
          <> field_name
          <> "', which is the name of a module that the generated code uses, and the column is a composite type; rename it with AS in the SQL",
      ))
    False -> Ok(make_field(typed, field_name))
  }
}

fn make_field(typed: TypedColumn, field_name: String) -> Field {
  Field(
    name: field_name,
    column: typed.column.name,
    gleam_type: typed.gleam_type,
    optional: !typed.column.not_null,
    promised: typed.column.reason == NotNullHint,
    elements_promised: typed.elements_promised,
  )
}

/// Marks the array columns that a `-- not null elements:` hint names.
/// Refuses a name that is not a result column, or a column that is not an
/// array.
fn set_element_promise(
  analyzer: Analyzer,
  context: Context,
  relations: List(String),
  columns: List(TypedColumn),
) -> Result(List(TypedColumn), List(Problem)) {
  let named = context.hints.element_names
  use Nil <- result.map(
    list.map(named, validate_element_name(
      analyzer,
      context,
      relations,
      columns,
      _,
    ))
    |> join_results
    |> replace(Nil),
  )
  list.map(columns, set_element_flag(_, named))
}

fn validate_element_name(
  analyzer: Analyzer,
  context: Context,
  relations: List(String),
  columns: List(TypedColumn),
  hinted: NamedLine,
) -> Result(Nil, Problem) {
  let start = "hint 'not null elements: " <> hinted.name <> "' "
  validate_element_column(
    columns,
    hinted,
    Problem(file: context.file, line: hinted.line, message: _),
    start,
    analyzer,
    relations,
  )
}

/// Tells why a name is not a result column: it is a column of a table that
/// the statement reads but does not return, or no column at all.
fn format_missing_column_text(
  analyzer: Analyzer,
  relations: List(String),
  columns: List(TypedColumn),
  name: String,
) -> String {
  let found =
    load_catalog_rows(
      analyzer,
      "dream_model.relation_column",
      relation_column_sql,
      relations,
      name,
      single(codec.text),
    )
    |> result.unwrap([])
  let result_text = format_columns(columns)
  case found {
    [] -> "names an unknown column; " <> result_text
    tables ->
      "names "
      <> join(tables, ", ")
      <> ", which is not in the result of the statement; return it, or remove it from the hint ("
      <> result_text
      <> ")"
  }
}

fn validate_duplicate_fields(
  context: Context,
  fields: List(Field),
  line: Int,
) -> Result(Nil, List(Problem)) {
  let names = list.map(fields, get_field_name)
  case find_first_duplicate(names) {
    Ok(duplicate) ->
      Error([
        Problem(
          file: context.file,
          line:,
          message: "two result columns give the field name '"
            <> duplicate
            <> "'; rename one with AS in the SQL",
        ),
      ])
    Error(Nil) -> Ok(Nil)
  }
}

fn find_first_duplicate(names: List(String)) -> Result(String, Nil) {
  // index_map supplies the name and index. Check the later names in this list.
  index_map(names, fn(found, index) { get_following_names(found, index, names) })
  |> find(is_duplicate_name)
  |> result.map(get_name)
}

// --- Unique constraints ----------------------------------------------------

fn find_unique(
  analyzer: Analyzer,
  context: Context,
  written: List(String),
) -> Result(List(String), List(Problem)) {
  list.map(context.hints.unique, find_unique_hint(analyzer, context, written, _))
  |> join_results
  |> result.map(flatten)
}

fn find_unique_hint(
  analyzer: Analyzer,
  context: Context,
  written: List(String),
  hint: UniqueHint,
) -> Result(List(String), Problem) {
  use <- validate_write_target(written, Problem(
    file: context.file,
    line: hint.line,
    message: _,
  ))
  use rows <- try(
    load_catalog_rows(
      analyzer,
      "dream_model.unique_constraint",
      unique_sql,
      written,
      hint.constraint,
      single(codec.text),
    )
    |> map_error(format_error)
    |> map_error(Problem(file: context.file, line: hint.line, message: _)),
  )
  case rows {
    [] ->
      Error(Problem(
        file: context.file,
        line: hint.line,
        message: "'"
          <> hint.constraint
          <> "' is not a unique constraint, a primary key or a unique index of "
          <> join(written, ", "),
      ))
    names -> {
      use Nil <- result.map(
        validate_distinct_names(analyzer, written, hint, Problem(
          file: context.file,
          line: hint.line,
          message: _,
        )),
      )
      names
    }
  }
}

/// Refuses a unique hint whose name another index or constraint of the
/// database also has. A violation names only its constraint, so the other
/// object would give the `Conflict` of the hint.
fn validate_distinct_names(
  analyzer: Analyzer,
  written: List(String),
  hint: UniqueHint,
  problem: fn(String) -> Problem,
) -> Result(Nil, Problem) {
  use rows <- try(
    load_catalog_rows(
      analyzer,
      "dream_model.same_name",
      same_name_sql,
      written,
      hint.constraint,
      role_and_description(),
    )
    |> map_error(format_error)
    |> map_error(problem),
  )
  let hinted = get_descriptions(rows, "hinted")
  case get_descriptions(rows, "other") {
    [] -> Ok(Nil)
    others ->
      Error(problem(
        "the name '"
        <> hint.constraint
        <> "' belongs to "
        <> join(hinted, " and ")
        <> ", and also to "
        <> join(others, " and ")
        <> "; PostgreSQL names a violation only by the name of its constraint, so a violation of the other object would give this Conflict; rename one of them",
      ))
  }
}

fn get_descriptions(
  rows: List(#(String, String)),
  role: String,
) -> List(String) {
  filter_map(rows, find_role_text(_, role))
}

fn role_and_description() -> Row(#(String, String)) {
  use role <- column(codec.text)
  use description <- column(codec.text)
  row(#(role, description))
}

/// Runs a catalog query whose parameters are a list of relations and a
/// name, on the catalog connection of the analyzer.
fn load_catalog_rows(
  analyzer: Analyzer,
  query_name: String,
  sql: String,
  relations: List(String),
  name: String,
  reader: Row(a),
) -> Result(List(a), Error(PostgresError)) {
  query(sql)
  |> named(query_name)
  |> parameter(array(codec.text), relations)
  |> parameter(codec.text, name)
  |> all(reader, catalog_connection(analyzer))
}

fn validate_write_target(
  written: List(String),
  problem: fn(String) -> Problem,
  next: fn() -> Result(List(String), Problem),
) -> Result(List(String), Problem) {
  case written {
    [] ->
      Error(problem(
        "the statement writes no table, so no unique constraint can fail; remove the hint",
      ))
    _ -> next()
  }
}

// --- Parameters ------------------------------------------------------------

fn find_arguments(
  context: Context,
  types: Types,
  parameters: List(Parameter),
) -> Result(List(Argument), List(Problem)) {
  let named = set_parameter_names(context, parameters)
  let typed =
    list.map(parameters, find_parameter(_, context, types))
    |> join_results
  use #(names, types) <- try(case named, typed {
    Ok(names), Ok(types) -> Ok(#(names, types))
    _, _ -> Error(append(get_error_list(named), get_error_list(typed)))
  })
  let arguments =
    zip(parameters, zip(names, types))
    |> list.map(create_argument)
  use Nil <- try(validate_reserved_names(context, parameters, arguments))
  get_nullable_elements(context, arguments)
}

/// Refuses a parameter of a composite type with the name of a module that
/// the generated function names: see `module_names`.
fn validate_reserved_names(
  context: Context,
  parameters: List(Parameter),
  arguments: List(Argument),
) -> Result(Nil, List(Problem)) {
  let problems =
    zip(parameters, arguments)
    |> filter_map(find_reserved_argument(_, context))
  case problems {
    [] -> Ok(Nil)
    _ -> Error(problems)
  }
}

/// Marks the array parameters that a `-- nullable elements:` hint names.
/// Refuses a name that is not a parameter, or a parameter that is not an
/// array.
fn get_nullable_elements(
  context: Context,
  arguments: List(Argument),
) -> Result(List(Argument), List(Problem)) {
  let named = context.hints.nullable_element_names
  use Nil <- result.map(
    list.map(named, validate_nullable_name(context, arguments, _))
    |> join_results
    |> replace(Nil),
  )
  list.map(arguments, set_nullable_elements(_, named))
}

fn validate_nullable_name(
  context: Context,
  arguments: List(Argument),
  hinted: NamedLine,
) -> Result(Nil, Problem) {
  validate_nullable_argument(arguments, hinted, create_nullable_problem(
    _,
    context,
    hinted,
  ))
}

fn set_parameter_names(
  context: Context,
  parameters: List(Parameter),
) -> Result(List(String), List(Problem)) {
  case parse_hints(context.sql).parameters {
    Some(names) -> get_names_from_hint(context, names, length(parameters))
    None -> get_names_from_columns(context, parameters)
  }
}

fn get_names_from_hint(
  context: Context,
  names: List(String),
  count: Int,
) -> Result(List(String), List(Problem)) {
  let line =
    option.unwrap(context.hints.parameters_line, context.statement_line)

  let checked =
    list.map(
      names,
      parse_hinted_name(_, Problem(file: context.file, line:, message: _)),
    )
    |> join_results
  use names <- try(checked)
  use <- validate_count(count, length(names), Problem(
    file: context.file,
    line:,
    message: _,
  ))
  validate_unique_names(context, names, Some(line), join(names, ", "))
}

fn validate_count(
  count: Int,
  hinted: Int,
  problem: fn(String) -> Problem,
  next: fn() -> Result(List(String), List(Problem)),
) -> Result(List(String), List(Problem)) {
  case count == hinted {
    True -> next()
    False ->
      Error([
        problem(
          "the 'params' hint names "
          <> to_string(hinted)
          <> " parameters, and the statement has "
          <> to_string(count)
          <> "; name every parameter, in order",
        ),
      ])
  }
}

fn validate_hinted_name(
  argument_name: String,
  problem: fn(String) -> Problem,
) -> Result(String, Problem) {
  let is_valid = name.format_value_name(argument_name) == Ok(argument_name)
  let is_reserved = is_reserved_argument_name(argument_name)
  validate_argument_name(is_valid, is_reserved, argument_name, problem)
}

fn get_names_from_columns(
  context: Context,
  parameters: List(Parameter),
) -> Result(List(String), List(Problem)) {
  let suggestion = build_suggested_names(parameters)
  use names <- try(
    list.map(parameters, get_name_from_columns(context, _, suggestion))
    |> join_results,
  )
  validate_unique_names(context, names, None, suggestion)
}

/// A `-- params:` line for the message of a refusal: the name of the column
/// of each parameter that has one, `value_<n>` for the others, and the
/// position after a name that is taken.
fn build_suggested_names(parameters: List(Parameter)) -> String {
  let bases = list.map(parameters, get_parameter_columns)
  // index_map supplies a base and index. Suggestions must be unique in this query.
  index_map(bases, fn(pair, index) { get_unique_suggestion(pair, index, bases) })
  |> join(", ")
}

fn get_name_from_columns(
  context: Context,
  parameter: Parameter,
  suggestion: String,
) -> Result(String, Problem) {
  let placeholder = "$" <> to_string(parameter.position)

  let columns =
    list.map(parameter.columns, get_column_name_reference)
    |> list.unique
  find_column_name(
    columns,
    create_name_problem(_, context, parameter, suggestion),
    placeholder,
  )
}

fn get_name_after_column(
  column: String,
  placeholder: String,
  problem: fn(String) -> Problem,
) -> Result(String, Problem) {
  let argument_name = name.format_value_name(column)
  let is_reserved = is_reserved_argument_name(result.unwrap(argument_name, ""))
  get_available_name(argument_name, is_reserved, problem, placeholder, column)
}

fn validate_unique_names(
  context: Context,
  names: List(String),
  hint_line: Option(Int),
  suggestion: String,
) -> Result(List(String), List(Problem)) {
  use duplicate <- result_to_refusal(find_first_duplicate(names), names)
  let positions =
    index_map(names, get_name_position)
    |> filter(has_duplicate_name(_, duplicate))
    |> list.map(get_position)
  let line =
    // lazy_unwrap takes a zero-argument fallback. Read the SQL only if there is no parameter hint.
    lazy_unwrap(hint_line, fn() { get_first_parameter_line(context, positions) })
  Error([
    Problem(
      file: context.file,
      line:,
      message: "the parameters "
        <> join(list.map(positions, format_placeholder), " and ")
        <> " would all be named '"
        <> duplicate
        <> "'; name every parameter, in order, with a line like '-- params: "
        <> suggestion
        <> "'",
    ),
  ])
}

/// Runs `next` with the value of `found`, or returns `Ok(names)` when
/// there is none.
fn result_to_refusal(
  found: Result(String, Nil),
  names: List(String),
  next: fn(String) -> Result(List(String), List(Problem)),
) -> Result(List(String), List(Problem)) {
  case found {
    Ok(duplicate) -> next(duplicate)
    Error(Nil) -> Ok(names)
  }
}

/// The line of the first `$n` of the SQL, outside comment lines.
fn format_parameter_line(context: Context, position: Int) -> Int {
  let placeholder = "$" <> to_string(position)
  split(context.sql, "\n")
  |> index_map(get_line_entry)
  |> find(contains_placeholder(_, placeholder))
  |> result.map(get_position)
  |> result.unwrap(context.statement_line)
}

fn has_placeholder(text: String, placeholder: String) -> Bool {
  split(text, placeholder)
  |> drop(1)
  |> any(is_placeholder_boundary)
}

fn create_query_problem(line, message, file) {
  [Problem(file:, line:, message:)]
}

fn is_comment_line(text) -> Bool {
  let trimmed = trim(text)
  trimmed == "" || starts_with(trimmed, "--")
}

fn get_column_oid(column: Column) {
  column.type_oid
}

fn get_parameter_oid(parameter: Parameter) {
  parameter.type_oid
}

fn create_database_problems(error, context) {
  [database_problem(context, error)]
}

fn create_hint_problem(hint_error, context: Context) {
  Problem(
    file: context.file,
    line: format_hint_error_line(context, hint_error),
    message: hint_error_to_string(hint_error),
  )
}

fn has_hint_name(named: NamedLine, error: HintError) -> Bool {
  named.name == error.name
}

fn get_hint_line(named: NamedLine) {
  named.line
}

fn create_column_problem(refusal, context: Context, column: Column) {
  Problem(
    file: context.file,
    line: context.statement_line,
    message: "the column '"
      <> column.name
      <> "' "
      <> gleam_type.format_refusal_text(refusal, column.name, False),
  )
}

fn find_column(column: Column, types, context) {
  gleam_type.resolve(types, column.type_oid)
  |> result.map(TypedColumn(column, _, False))
  |> map_error(create_column_problem(_, context, column))
}

fn get_column_name(typed: TypedColumn) {
  typed.column.name
}

fn create_field(typed, index, context, line) {
  set_field_name(context, typed, index + 1, line)
}

fn has_column_name(hinted: NamedLine, typed: TypedColumn) -> Bool {
  hinted.name == typed.column.name
}

fn set_element_flag(typed, named) {
  TypedColumn(..typed, elements_promised: any(named, has_column_name(_, typed)))
}

fn matches_element_name(typed: TypedColumn, hinted: NamedLine) {
  typed.column.name == hinted.name
}

fn get_field_name(field: Field) {
  field.name
}

fn get_following_names(found, index, names) {
  #(found, drop(names, index + 1))
}

fn get_name(pair: #(String, List(String))) {
  pair.0
}

fn find_role_text(row: #(String, String), role) {
  case row.0 == role {
    True -> Ok(row.1)
    False -> Error(Nil)
  }
}

fn create_parameter_problem(
  message,
  context: Context,
  parameter: Parameter,
  placeholder,
) {
  Problem(
    file: context.file,
    line: format_parameter_line(context, parameter.position),
    message: "the parameter " <> placeholder <> " " <> message,
  )
}

fn format_parameter_problem(refusal, problem, placeholder) {
  problem(gleam_type.format_refusal_text(refusal, placeholder, True))
}

fn find_parameter(parameter: Parameter, context, types) {
  let placeholder = "$" <> to_string(parameter.position)

  gleam_type.resolve(types, parameter.type_oid)
  |> map_error(format_parameter_problem(
    _,
    create_parameter_problem(_, context, parameter, placeholder),
    placeholder,
  ))
}

fn create_argument(entry: #(Parameter, #(String, GleamType))) {
  let #(parameter, #(argument_name, gleam_type)) = entry
  Argument(
    name: argument_name,
    gleam_type:,
    optional: parameter.optional,
    nullable_elements: False,
  )
}

fn find_reserved_argument(entry: #(Parameter, Argument), context: Context) {
  let #(parameter, argument) = entry
  case is_module_shadowed(argument.name, argument.gleam_type) {
    True ->
      Ok(Problem(
        file: context.file,
        line: format_parameter_line(context, parameter.position),
        message: "the parameter name '"
          <> argument.name
          <> "' is the name of a module that the generated function uses, and the parameter is a composite type; choose another name with a '-- params:' hint",
      ))
    False -> Error(Nil)
  }
}

fn has_argument_name(hinted: NamedLine, argument: Argument) -> Bool {
  hinted.name == argument.name
}

fn set_nullable_elements(argument, named) {
  Argument(
    ..argument,
    nullable_elements: any(named, has_argument_name(_, argument)),
  )
}

fn create_nullable_problem(message, context: Context, hinted: NamedLine) {
  Problem(
    file: context.file,
    line: hinted.line,
    message: "hint 'nullable elements: " <> hinted.name <> "' " <> message,
  )
}

fn matches_argument_name(argument: Argument, hinted: NamedLine) {
  argument.name == hinted.name
}

fn parse_hinted_name(hinted, problem) {
  let argument_name = case ends_with(hinted, "?") {
    True -> drop_end(hinted, 1)
    False -> hinted
  }
  validate_hinted_name(argument_name, problem)
}

fn get_column_name_reference(column: TableColumn) {
  column.column
}

fn get_parameter_columns(parameter: Parameter) {
  let columns =
    list.map(parameter.columns, get_column_name_reference) |> list.unique
  let base = case columns {
    [column] -> name.format_value_name(column) |> result.unwrap("")
    _ -> ""
  }
  #(base, parameter)
}

fn has_suggestion_base(earlier: #(String, Parameter), base) -> Bool {
  earlier.0 == base
}

fn get_unique_suggestion(pair: #(String, Parameter), index, bases) {
  let #(base, parameter) = pair
  let position = to_string(parameter.position)
  let taken =
    take(bases, index)
    |> any(has_suggestion_base(_, base))
  let suggested = get_suggestion_base(base, taken, position)
  case parameter.optional {
    True -> suggested <> "?"
    False -> suggested
  }
}

fn create_name_problem(
  message,
  context: Context,
  parameter: Parameter,
  suggestion,
) {
  Problem(
    file: context.file,
    line: format_parameter_line(context, parameter.position),
    message: message
      <> "; name every parameter, in order, with a line like '-- params: "
      <> suggestion
      <> "'",
  )
}

fn get_name_position(argument_name, index) {
  #(argument_name, index + 1)
}

fn has_duplicate_name(pair: #(String, Int), duplicate) -> Bool {
  pair.0 == duplicate
}

fn get_position(pair: #(String, Int)) {
  pair.1
}

fn get_first_parameter_line(context, positions) {
  format_parameter_line(context, list.first(positions) |> result.unwrap(1))
}

fn format_placeholder(position) {
  "$" <> to_string(position)
}

fn get_line_entry(text, index) {
  #(text, index + 1)
}

fn contains_placeholder(pair: #(String, Int), placeholder) {
  !starts_with(trim_start(pair.0), "--") && has_placeholder(pair.0, placeholder)
}

fn is_placeholder_boundary(after) -> Bool {
  !string.contains("0123456789", slice(after, 0, 1)) || after == ""
}

fn build_query_output(
  context: Context,
  columns: List(TypedColumn),
  local: TypeName,
) -> Result(#(Returns, Output), List(Problem)) {
  case context.hints.returns, columns {
    None, [] -> Ok(#(ReturnsNone, NoOutput))
    None, _ ->
      get_record_output(
        context,
        ReturnsMany,
        local,
        columns,
        context.statement_line,
      )
    Some(ReturnsHint(ReturnsNone, _, _)), [] -> Ok(#(ReturnsNone, NoOutput))
    Some(ReturnsHint(ReturnsNone, _, line)), _ ->
      refuse_output(
        context.file,
        line,
        "'returns: "
          <> returns_to_string(ReturnsNone)
          <> "', and the statement returns the columns "
          <> get_column_list(columns)
          <> "; remove the columns or write another returns form",
      )
    Some(ReturnsHint(returns, _, line)), [] ->
      refuse_output(
        context.file,
        line,
        "'returns: "
          <> returns_to_string(returns)
          <> "' needs result columns, and the statement returns none; write 'returns: none'",
      )
    Some(ReturnsHint(returns, None, _)), [single] ->
      Ok(#(returns, ValueOutput(make_field(single, single.column.name))))
    Some(ReturnsHint(returns, None, line)), _ ->
      get_record_output(context, returns, local, columns, line)
    Some(ReturnsHint(returns, Some(type_name), line)), _ ->
      get_record_output(context, returns, type_name, columns, line)
  }
}

fn validate_element_column(
  columns: List(TypedColumn),
  hinted: NamedLine,
  problem,
  start: String,
  analyzer: Analyzer,
  relations: List(String),
) {
  case find(columns, matches_element_name(_, hinted)) {
    Ok(TypedColumn(gleam_type: gleam_type.ListType(_), ..)) -> Ok(Nil)
    Ok(typed) ->
      Error(problem(
        start
        <> "names a column that is not an array: its Gleam type is "
        <> gleam_type.format_type_text(typed.gleam_type)
        <> "; the hint is only for array columns",
      ))
    Error(Nil) ->
      Error(problem(
        start
        <> format_missing_column_text(analyzer, relations, columns, hinted.name),
      ))
  }
}

fn format_columns(columns: List(TypedColumn)) -> String {
  case columns {
    [] -> "the statement returns no columns"
    _ -> "the result columns are " <> get_column_list(columns)
  }
}

fn validate_nullable_argument(
  arguments: List(Argument),
  hinted: NamedLine,
  problem,
) {
  case find(arguments, matches_argument_name(_, hinted)), arguments {
    Ok(Argument(gleam_type: gleam_type.ListType(_), ..)), _ -> Ok(Nil)
    Ok(argument), _ ->
      Error(problem(
        "names a parameter that is not an array: its Gleam type is "
        <> gleam_type.format_parameter_type_text(argument.gleam_type, False)
        <> "; the hint is only for array parameters",
      ))
    Error(Nil), [] ->
      Error(problem("names a parameter, and the statement has no parameters"))
    Error(Nil), _ ->
      Error(problem(
        "names an unknown parameter; the parameters are "
        <> join(list.map(arguments, get_argument_name), ", "),
      ))
  }
}

fn validate_argument_name(
  is_valid: Bool,
  is_reserved: Bool,
  argument_name: String,
  problem,
) {
  case is_valid, is_reserved {
    True, False -> Ok(argument_name)
    True, True ->
      Error(problem(
        "the parameter name '"
        <> argument_name
        <> "' is a name that the generated function uses itself: its connection; choose another name",
      ))
    False, _ ->
      Error(problem(
        "'"
        <> argument_name
        <> "' is not a Gleam name; write the parameter names in snake case, for example user_id",
      ))
  }
}

fn find_column_name(
  columns: List(String),
  problem,
  placeholder: String,
) -> Result(String, Problem) {
  case columns {
    [] ->
      Error(problem(
        "the parameter "
        <> placeholder
        <> " is not stored into or compared with a table column, so it has no name",
      ))
    [column] -> get_name_after_column(column, placeholder, problem)
    _ ->
      Error(problem(
        "the parameter "
        <> placeholder
        <> " is used with the columns "
        <> join(columns, " and ")
        <> ", so its name is not clear",
      ))
  }
}

fn get_available_name(
  argument_name,
  is_reserved: Bool,
  problem,
  placeholder: String,
  column: String,
) {
  case argument_name, is_reserved {
    Ok(argument_name), False -> Ok(argument_name)
    Ok(argument_name), True ->
      Error(problem(
        "the parameter "
        <> placeholder
        <> " would be named '"
        <> argument_name
        <> "', which the generated function uses itself",
      ))
    Error(Nil), _ ->
      Error(problem(
        "the column '"
        <> column
        <> "' of the parameter "
        <> placeholder
        <> " gives no Gleam name",
      ))
  }
}

fn get_suggestion_base(base: String, taken: Bool, position: String) -> String {
  case base, taken {
    "", _ -> "value_" <> position
    _, True -> base <> "_" <> position
    _, False -> base
  }
}

fn create_hint_diagnostic(error: query_hint.HintError, file) {
  Problem(file:, line: error.line, message: error.message)
}

fn is_duplicate_name(pair: #(String, List(String))) -> Bool {
  list.contains(pair.1, pair.0)
}

fn refuse_output(file, line, message) {
  Error([Problem(file:, line:, message:)])
}

fn get_column_reason(column: Column) -> ColumnReason {
  column.reason
}

fn get_parameter_reason(parameter: Parameter) -> ParameterReason {
  parameter.reason
}
