//// Gets PostgreSQL's analyzed and rewritten query for a SQL text.
////
//// A `server_text` connection opened with `tree_options` in its startup
//// `options` makes PostgreSQL send the rewritten query tree of each
//// statement it parses, in a LOG notice. `capture` parses and describes the
//// statement on such a connection, and reads the tree from that notice.
////
//// The connection reads the server's own encoding as bytes, because
//// PostgreSQL cuts the lines of the tree inside characters. PostgreSQL
//// converts between UTF-8 and its own encoding on the catalog connection,
//// with `convert_to` and `convert_from`, so every database goes the same
//// way.

import dream_errors.{type Error}
import dream_model/internal/postgres/node.{
  type Node, type ParseError, get_field, items, parse, parse_error_to_string,
  text,
}
import dream_model/internal/postgres/node_dump.{read}
import dream_postgres/codec.{array, bytea}
import dream_postgres/config.{type ServerNotice}
import dream_postgres/error.{type PostgresError, format_error}
import dream_postgres/pool.{type Connection}
import dream_postgres/query.{all, named, one, parameter, query}
import dream_postgres/raw.{type ColumnDescription, type ParameterDescription}
import dream_postgres/row.{single}
import dream_postgres/server_text.{type ServerTextConnection, describe}
import gleam/int.{to_string}
import gleam/list.{filter, filter_map, last, length, map, map2, take_while}
import gleam/option.{Some}
import gleam/result.{is_ok, map_error, replace_error, try}
import gleam/string.{concat, to_graphemes}

/// The startup `options` of a connection that sends the rewritten query
/// tree of each statement as a LOG notice.
pub const tree_options =
  "-c debug_print_rewritten=on -c debug_pretty_print=on -c client_min_messages=log"

/// The oldest PostgreSQL major version that dream_model supports.
pub const oldest_version = 16

/// The newest PostgreSQL major version that dream_model is tested on.
pub const newest_version = 19

/// A result column, as Describe tells it.
pub type Field {
  Field(
    name: String,
    /// The oid of the table of the column, or 0 when the column is not a
    /// plain table column.
    table_oid: Int,
    /// The column number in that table, or 0.
    column_number: Int,
    type_oid: Int,
  )
}

/// What Describe tells about a statement.
pub type Description {
  Description(parameter_types: List(Int), fields: List(Field))
}

/// The analyzed query, and what Describe told about the statement.
pub type Captured {
  Captured(
    query: Node,
    description: Description,
    /// The number of queries that rewriting gave. It is more than 1 when a
    /// rule adds queries, for example a `DO ALSO` rule. The other queries
    /// run too, and can use each parameter anywhere.
    queries: Int,
  )
}

/// Why the query tree cannot be used.
pub type TreeError {
  /// The server version is older than `oldest_version`.
  VersionTooOld(version: String)
  /// The server version is newer than `newest_version`.
  VersionNotTested(version: String)
  /// The `server_version` parameter does not start with a number.
  UnknownVersion(version: String)
  /// PostgreSQL did not accept the statement, or the connection failed.
  QueryFailed(error: Error(PostgresError))
  /// The connection did not get the notice with the query tree. It was not
  /// opened with `tree_options`.
  NoTreeNotice
  /// The notice text is not text that PostgreSQL's
  /// `pretty_format_node_dump` writes: no node text gives these lines.
  UnreadableLines
  /// The notice text is not valid node text.
  UnreadableTree(error: ParseError)
  /// Rewriting gave `queries` queries, and `main` of them return the
  /// statement's result. dream_model needs exactly one.
  WrongQueryCount(queries: Int, main: Int)
}

/// Reads the major version from the `server_version` parameter, for
/// example 16 from `"16.16"` or 19 from `"19beta1"`, and checks that
/// dream_model supports it.
pub fn validate_version(server_version: String) -> Result(Int, TreeError) {
  let digits =
    to_graphemes(server_version)
    |> take_while(is_version_number)
    |> concat
  use major <- try(
    int.parse(digits) |> replace_error(UnknownVersion(server_version)),
  )
  validate_server_version(major, server_version)
}

/// Parses and describes `sql` on `tree_connection`, opened with
/// `tree_options`, and returns the one rewritten query that returns the
/// statement's result. `catalog_connection` converts between UTF-8 and
/// the database's encoding.
pub fn capture(
  tree_connection: ServerTextConnection,
  sql: String,
  catalog_connection: Connection,
) -> Result(Captured, TreeError) {
  use sql_bytes <- try(
    query("SELECT convert_to($1, getdatabaseencoding())")
    |> named("dream_model.encode_sql")
    |> parameter(codec.text, sql)
    |> one(single(bytea), catalog_connection)
    |> map_error(QueryFailed),
  )
  use described <- try(
    describe(tree_connection, sql_bytes) |> map_error(QueryFailed),
  )
  use output <- try(find_tree_text(described.notices))
  use parsed <- try(parse_tree(output, catalog_connection))
  use names <- try(get_column_names(
    described.description.columns,
    catalog_connection,
  ))
  let description =
    Description(
      parameter_types: map(described.description.parameters, get_parameter_type),
      fields: map2(described.description.columns, names, field),
    )
  let queries = items(parsed)
  let main = filter(queries, is_command_query)
  case main {
    [query] -> Ok(Captured(query:, description:, queries: length(queries)))
    _ -> Error(WrongQueryCount(length(queries), length(main)))
  }
}

/// Returns a readable message for a tree error.
pub fn error_to_string(error: TreeError) -> String {
  case error {
    VersionTooOld(version) ->
      "PostgreSQL "
      <> version
      <> " is not supported: dream_model needs PostgreSQL "
      <> to_string(oldest_version)
      <> " or newer, because older versions do not record which columns an outer join can make NULL"
    VersionNotTested(version) ->
      "PostgreSQL "
      <> version
      <> " is not supported yet: dream_model is tested on PostgreSQL "
      <> to_string(oldest_version)
      <> " to "
      <> to_string(newest_version)
      <> ", and it reads PostgreSQL's analyzed query, whose form can change in each major version"
    UnknownVersion(version) ->
      "cannot read the PostgreSQL version from \"" <> version <> "\""
    QueryFailed(error) -> format_error(error)
    NoTreeNotice ->
      "PostgreSQL sent no analyzed query; the connection must use the options "
      <> tree_options
    UnreadableLines ->
      "cannot read PostgreSQL's analyzed query: its lines are not lines that PostgreSQL's pretty_format_node_dump writes"
    UnreadableTree(error) ->
      "cannot read PostgreSQL's analyzed query: "
      <> parse_error_to_string(error)
    WrongQueryCount(queries, main) ->
      "rewriting gave "
      <> to_string(queries)
      <> " queries, and "
      <> to_string(main)
      <> " of them return the result; dream_model needs exactly one (rules can cause this)"
  }
}

fn find_tree_text(
  notices: List(ServerNotice(BitArray)),
) -> Result(BitArray, TreeError) {
  notices
  |> filter_map(get_tree_detail)
  |> last
  |> replace_error(NoTreeNotice)
}

fn get_tree_detail(notice: ServerNotice(BitArray)) -> Result(BitArray, Nil) {
  case notice.message, notice.detail {
    <<"rewritten parse tree":utf8, _:bytes>>, Some(detail) -> Ok(detail)
    _, _ -> Error(Nil)
  }
}

/// Reads the node text back from PostgreSQL's lines, has PostgreSQL turn
/// it into UTF-8, and reads the tree.
fn parse_tree(
  output: BitArray,
  catalog_connection: Connection,
) -> Result(Node, TreeError) {
  use dump <- try(read(output) |> replace_error(UnreadableLines))
  use text <- try(
    query("SELECT convert_from($1, getdatabaseencoding())")
    |> named("dream_model.decode_tree")
    |> parameter(bytea, dump)
    |> one(single(codec.text), catalog_connection)
    |> map_error(QueryFailed),
  )
  parse(text) |> map_error(UnreadableTree)
}

/// The names of the result columns, which Describe gives in the
/// database's encoding, as UTF-8.
fn get_column_names(
  columns: List(ColumnDescription(BitArray)),
  catalog_connection: Connection,
) -> Result(List(String), TreeError) {
  query(
    "SELECT convert_from(name, getdatabaseencoding())
FROM unnest($1::bytea[]) WITH ORDINALITY AS names(name, position)
ORDER BY position",
  )
  |> named("dream_model.decode_column_names")
  |> parameter(array(bytea), map(columns, get_column_name))
  |> all(single(codec.text), catalog_connection)
  |> map_error(QueryFailed)
}

fn get_column_name(column: ColumnDescription(BitArray)) -> BitArray {
  column.name
}

fn get_parameter_type(parameter: ParameterDescription) -> Int {
  parameter.type_id
}

fn field(column: ColumnDescription(BitArray), name: String) -> Field {
  Field(
    name:,
    table_oid: column.table_id,
    column_number: column.column_number,
    type_oid: column.type_id,
  )
}

fn is_version_number(character) -> Bool {
  is_ok(int.parse(character))
}

fn is_command_query(query) -> Bool {
  text(get_field(query, "canSetTag")) == "true"
}

fn validate_server_version(
  major: Int,
  server_version: String,
) -> Result(Int, TreeError) {
  case major < oldest_version, major > newest_version {
    True, _ -> Error(VersionTooOld(server_version))
    _, True -> Error(VersionNotTested(server_version))
    False, False -> Ok(major)
  }
}
