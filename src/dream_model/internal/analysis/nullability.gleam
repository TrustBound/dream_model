//// Decides, for each result column and each parameter of a SQL statement,
//// whether it can be NULL. The code generator types the ones that can be
//// NULL as `Option`.
////
//// An `Analyzer` holds two connections to the database: one that receives
//// PostgreSQL's analyzed query tree, and one for catalog lookups. It keeps
//// the catalog facts that it read, so each `analyze` returns the analyzer
//// to use next.
////
//// `connect` opens the analyzer, `analyze` decides one statement and
//// returns the analyzer to use for the next one, and `close` closes both
//// connections.
////
//// The rules are in `dream_model/internal/nullability/rules`, the reasons in
//// `dream_model/decision`.

import dream_errors.{type Error}
import dream_model/decision.{
  type Column, type HintError, type Parameter, type TableColumn, Column,
  HintNamesTableColumn, HintNamesUnknownColumn, HintNotNeeded, NotNullHint,
  NullableHint, Parameter, ParamsHint, Table, TableColumn,
  column_reason_to_string,
}
import dream_model/internal/nullability/hint.{
  type Hints, is_optional_parameter, parse_hints,
}
import dream_model/internal/nullability/rules.{
  type ParameterRule, type Traced, get_catalog_oids, get_output_entries,
  get_parameters, get_type_oids, walk_output_columns,
}
import dream_model/internal/postgres/catalog.{
  type Catalog, get_attribute, get_relation,
}
import dream_model/internal/postgres/node.{
  type Node, get_field, get_range_entry, integers, text as node_text,
}
import dream_model/internal/postgres/parameter_column.{
  type ParameterUse, find_uses, find_written_relations,
}
import dream_model/internal/postgres/tree.{
  type Field, type TreeError, Captured, capture, tree_options, validate_version,
}
import dream_postgres/codec.{text}
import dream_postgres/config.{set_pool_size}
import dream_postgres/error.{type PostgresError, format_error}
import dream_postgres/pool.{type Connection, start_pool, stop_pool}
import dream_postgres/query.{named, one, query}
import dream_postgres/row.{single}
import dream_postgres/server_text.{
  type ServerTextConnection, start_connection, stop_connection,
}
import dream_postgres/url.{parse_database_url}
import gleam/bool.{guard}
import gleam/int.{to_string}
import gleam/list.{
  append, contains, filter, filter_map, flat_map, index_map, length, map2, sort,
  unique, zip,
}
import gleam/option.{type Option, None, Some, from_result, to_result}
import gleam/result.{map_error, try, unwrap}
import gleam/string.{compare, join}

/// The table column identified by PostgreSQL Describe. Expressions and
/// columns without usable catalog information have no source here.
pub type Source {
  Source(table: String, column: String, not_null: Bool, join_kind: String)
}

/// What `analyze` decides for one statement.
pub type Analysis {
  Analysis(
    columns: List(Column),
    sources: List(Option(Source)),
    parameters: List(Parameter),
    /// Every relation whose catalog facts the analysis read: each table or
    /// view of the statement, with every child table and partition, as
    /// `TableColumn.table` writes it, sorted.
    relations: List(String),
    /// The tables that the statement writes (INSERT, UPDATE, DELETE,
    /// MERGE, also in a CTE), sorted.
    written_relations: List(String),
    /// Each type that a node of the query tree has, also a type that the
    /// statement names only in a cast, such as `$1::mood`, by oid.
    types: List(Int),
  )
}

/// Why a statement cannot be analyzed.
pub type AnalysisError {
  /// The connection failed, or a catalog query failed.
  DatabaseFailed(error: Error(PostgresError))
  /// The server version is not supported, or the query tree cannot be read.
  TreeFailed(error: TreeError)
  /// The tree and Describe disagree on the number of result columns.
  ColumnCountMismatch(tree_columns: Int, described_columns: Int)
  /// One or more hints are refused.
  HintsRefused(errors: List(HintError))
}

/// Two connections to one database, and the catalog facts read so far: a
/// connection that reads the analyzed query of each statement, and a pool
/// of one connection for the catalog queries.
pub opaque type Analyzer {
  Analyzer(
    tree_connection: ServerTextConnection,
    catalog_connection: Connection,
    catalog: Catalog,
  )
}

/// Connects to the database at a `postgresql://` URL and checks that
/// dream_model supports the server version.
pub fn connect(url: String) -> Result(Analyzer, AnalysisError) {
  use config <- try(parse_database_url(url) |> map_error(DatabaseFailed))
  use catalog_connection <- try(
    config
    |> set_pool_size(1)
    |> start_pool
    |> map_error(DatabaseFailed),
  )
  let opened = {
    use server_version <- try(
      query("SELECT current_setting('server_version')")
      |> named("dream_model.server_version")
      |> one(single(text), catalog_connection)
      |> map_error(DatabaseFailed),
    )
    use version <- try(
      validate_version(server_version) |> map_error(TreeFailed),
    )
    use tree_connection <- try(
      start_connection(config, options: tree_options)
      |> map_error(DatabaseFailed),
    )
    Ok(Analyzer(
      tree_connection:,
      catalog_connection:,
      catalog: catalog.new(version),
    ))
  }
  map_error(opened, stop_after_failure(_, catalog_connection))
}

/// Returns the major version of the server, for example 17.
pub fn version(analyzer: Analyzer) -> Int {
  catalog.version(analyzer.catalog)
}

/// Closes both connections.
pub fn close(analyzer: Analyzer) -> Nil {
  stop_connection(analyzer.tree_connection)
  stop_pool(analyzer.catalog_connection)
}

/// The connection of the catalog queries. The generator reads the catalog
/// facts that the NULL rules do not need with it: types, unique
/// constraints and the schema fingerprint.
pub fn catalog_connection(analyzer: Analyzer) -> Connection {
  analyzer.catalog_connection
}

/// Decides each result column and parameter of one SQL statement, with the
/// hints in its comments. Returns the analyzer to use next: it holds the
/// catalog facts read for this statement.
pub fn analyze(
  analyzer: Analyzer,
  sql: String,
) -> Result(#(Analysis, Analyzer), AnalysisError) {
  let hints = parse_hints(sql)
  use captured <- try(
    capture(analyzer.tree_connection, sql, analyzer.catalog_connection)
    |> map_error(TreeFailed),
  )
  let Captured(query:, description:, queries:) = captured
  let oids = get_catalog_oids(query)
  use catalog <- try(
    catalog.load(
      analyzer.catalog,
      oids.relations,
      oids.functions,
      oids.types,
      analyzer.catalog_connection,
    )
    |> map_error(DatabaseFailed),
  )
  let analyzer = Analyzer(..analyzer, catalog:)
  let field_count = length(description.fields)
  let entries = get_output_entries(query)
  let entry_count = length(entries)
  use <- guard(
    when: field_count != entry_count,
    return: Error(ColumnCountMismatch(entry_count, field_count)),
  )
  let traced = walk_output_columns(query, field_count, catalog)
  let columns = map2(description.fields, traced, create_output_column)
  use columns <- try(apply_hints(columns, hints))
  let uses = find_uses(query)
  let parameters =
    get_parameters(query, length(description.parameter_types), queries, catalog)
    |> zip(description.parameter_types)
    // index_map supplies the parameter and index. The schema and hints belong to this query.
    |> index_map(fn(pair, index) {
      create_parameter(pair, index, uses, catalog, hints)
    })
  let relations =
    flat_map(oids.relations, load_relation_family(_, catalog))
    |> get_relation_names(catalog)
  let written_relations =
    find_written_relations(query)
    |> get_relation_names(catalog)
  Ok(#(
    Analysis(
      columns:,
      sources: zip(description.fields, entries)
        |> list.map(get_source(_, query, catalog))
        |> list.map(from_result),
      parameters:,
      relations:,
      written_relations:,
      types: get_type_oids(query),
    ),
    analyzer,
  ))
}

/// Returns a readable message for an analysis error.
pub fn error_to_string(error: AnalysisError) -> String {
  case error {
    DatabaseFailed(error) -> format_error(error)
    TreeFailed(error) -> tree.error_to_string(error)
    ColumnCountMismatch(tree_columns, described_columns) ->
      "the analyzed query has "
      <> to_string(tree_columns)
      <> " result columns, and Describe reported "
      <> to_string(described_columns)
    HintsRefused(errors) ->
      list.map(errors, hint_error_to_string)
      |> join("; ")
  }
}

/// Returns a readable message for a refused hint.
pub fn hint_error_to_string(error: HintError) -> String {
  case error {
    HintNamesTableColumn(name, why) ->
      "hint 'not null: "
      <> name
      <> "' names a table column; the schema decides it ("
      <> column_reason_to_string(why)
      <> ")"
    HintNotNeeded(name, why) ->
      "hint 'not null: "
      <> name
      <> "' is not needed: the column is never NULL by rule ("
      <> column_reason_to_string(why)
      <> "); remove the hint"
    HintNamesUnknownColumn(name) ->
      "hint names '" <> name <> "', which is not a result column"
  }
}

/// Stops the pool after a failure, and returns the failure.
fn stop_after_failure(
  error: AnalysisError,
  connection: Connection,
) -> AnalysisError {
  stop_pool(connection)
  error
}

fn set_parameter_columns(
  uses: List(ParameterUse),
  position: Int,
  catalog: Catalog,
) -> List(TableColumn) {
  filter(uses, has_position(_, position))
  |> filter_map(get_parameter_column(_, catalog))
  |> unique
}

fn set_table_column(
  column: parameter_column.TableColumn,
  catalog: Catalog,
) -> Result(TableColumn, Nil) {
  use relation <- try(catalog.get_relation(catalog, column.relation))
  use attribute <- result.map(catalog.get_attribute(relation, column.column))
  TableColumn(table: relation.name, column: attribute.name)
}

fn get_relation_names(oids: List(Int), catalog: Catalog) -> List(String) {
  filter_map(oids, catalog.get_relation(catalog, _))
  |> list.map(get_relation_name)
  |> unique
  |> sort(compare)
}

fn apply_hints(
  columns: List(Column),
  hints: Hints,
) -> Result(List(Column), AnalysisError) {
  let decided = list.map(columns, apply_not_null_hint(_, hints))
  let columns = list.map(decided, apply_hint_to_column(_, hints))
  let errors = filter_map(decided, get_hint_error)
  let names = list.map(columns, get_column_name)
  let unknown =
    append(hints.not_null, hints.nullable)
    |> unique
    |> filter(is_unknown_name(_, names))
    |> sort(compare)
    |> list.map(HintNamesUnknownColumn)
  case append(errors, unknown) {
    [] -> Ok(columns)
    errors -> Error(HintsRefused(errors))
  }
}

fn apply_not_null_hint(
  column: Column,
  hints: Hints,
) -> #(Column, Option(HintError)) {
  let hinted = contains(hints.not_null, column.name)
  get_hint_result(hinted, column)
}

fn apply_nullable_hint(column: Column, hints: Hints) -> Column {
  case contains(hints.nullable, column.name) {
    True -> Column(..column, not_null: False, reason: NullableHint)
    False -> column
  }
}

fn apply_parameter_hint(parameter: Parameter, hints: Hints) -> Parameter {
  case is_optional_parameter(hints, parameter.position) {
    True -> Parameter(..parameter, optional: True, reason: ParamsHint)
    False -> parameter
  }
}

fn create_parameter(pair: #(ParameterRule, Int), index, uses, catalog, hints) {
  let #(rule, type_oid) = pair
  apply_parameter_hint(
    Parameter(
      position: index + 1,
      type_oid:,
      optional: rule.optional,
      reason: rule.reason,
      columns: set_parameter_columns(uses, index + 1, catalog),
    ),
    hints,
  )
}

fn add_relation_id(relation: catalog.Relation, oid) {
  [oid, ..relation.descendants]
}

fn load_relation_family(oid, catalog) {
  catalog.get_relation(catalog, oid)
  |> result.map(add_relation_id(_, oid))
  |> unwrap([])
}

fn has_position(found: ParameterUse, position) -> Bool {
  found.parameter == position
}

fn get_relation_name(relation: catalog.Relation) {
  relation.name
}

fn get_column_name(column: Column) {
  column.name
}

fn is_unknown_name(name, names) -> Bool {
  !contains(names, name)
}

fn get_hint_result(
  hinted: Bool,
  column: Column,
) -> #(Column, Option(HintError)) {
  case hinted, column.origin, column.not_null {
    False, _, _ -> #(column, None)
    True, Table, _ -> #(
      column,
      Some(HintNamesTableColumn(column.name, column.reason)),
    )
    True, _, True -> #(column, Some(HintNotNeeded(column.name, column.reason)))
    True, _, False -> #(
      Column(..column, not_null: True, reason: NotNullHint),
      None,
    )
  }
}

fn create_output_column(field: Field, traced: Traced) {
  Column(
    name: field.name,
    type_oid: field.type_oid,
    not_null: traced.not_null,
    origin: traced.origin,
    reason: traced.reason,
  )
}

fn get_parameter_column(found: ParameterUse, catalog: Catalog) {
  set_table_column(found.column, catalog)
}

fn apply_hint_to_column(pair: #(Column, Option(HintError)), hints: Hints) {
  apply_nullable_hint(pair.0, hints)
}

fn get_hint_error(pair: #(Column, Option(HintError))) {
  to_result(pair.1, Nil)
}

fn get_source(
  pair: #(Field, Node),
  query: Node,
  catalog: Catalog,
) -> Result(Source, Nil) {
  let #(field, entry) = pair
  use relation <- result.try(get_relation(catalog, field.table_oid))
  use attribute <- result.map(get_attribute(relation, field.column_number))
  Source(
    relation.name,
    attribute.name,
    attribute.not_null,
    get_join_kind(entry, query),
  )
}

fn get_join_kind(entry: Node, query: Node) -> String {
  let variable = get_field(entry, "expr")
  case integers(get_field(variable, "varnullingrels")) {
    [first, ..] ->
      node_text(get_field(get_range_entry(query, first), "jointype"))
    [] -> ""
  }
}
