//// Gets PostgreSQL's analyzed and rewritten query for a SQL text.
////
//// A connection opened with `tree_options` in its startup `options` makes
//// PostgreSQL send the rewritten query tree of each statement it parses, in
//// a LOG notice. `capture` parses and describes the statement on such a
//// connection, and reads the tree from that notice.

import dream_model/postgres/node.{
  type Node, type ParseError, Empty, IntegerList, NodeList, Record, Token,
  get_field, integers, items, parse_error_to_string, text,
}
import dream_model/postgres/node_dump.{readings}
import dream_model/postgres/wire.{
  type Connection, type Description, type Notice, type WireError, describe,
  simple_query,
}
import gleam/bit_array.{byte_size, from_string, slice}
import gleam/dict.{type Dict, insert, map_values, new as new_dict, values}
import gleam/int.{to_string}
import gleam/list.{
  all, drop, filter, filter_map, first, flat_map, fold, key_find, last, length,
  map, reverse, take, take_while, unique,
}
import gleam/option.{type Option}
import gleam/result.{is_ok, map_error, replace_error, try, unwrap}
import gleam/string.{concat, join, to_graphemes}

/// The startup `options` of a connection that sends the rewritten query
/// tree of each statement as a LOG notice.
pub const tree_options =
  "-c debug_print_rewritten=on -c debug_pretty_print=off -c client_min_messages=log"

/// The oldest PostgreSQL major version that dream_model supports.
pub const oldest_version = 16

/// The newest PostgreSQL major version that dream_model is tested on.
pub const newest_version = 19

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
  QueryFailed(error: WireError)
  /// The connection did not get the notice with the query tree. It was not
  /// opened with `tree_options`.
  NoTreeNotice
  /// The notice text is not text that PostgreSQL's `format_node_dump`
  /// writes: no node text gives these lines.
  UnreadableLines
  /// A line break of the notice text has two readings that both give a
  /// query tree whose names agree with the catalog and with the column
  /// names that PostgreSQL gives each range table entry.
  /// `name` is the token at the line break, in the first reading.
  AmbiguousLineBreak(name: String)
  /// The notice text is not valid node text.
  UnreadableTree(error: ParseError)
  /// Rewriting gave `queries` queries, and `main` of them return the
  /// statement's result. dream_model needs exactly one.
  WrongQueryCount(queries: Int, main: Int)
}

/// Reads the major version from the `server_version` parameter, for
/// example 16 from `"16.16"` or 19 from `"19beta1"`, and checks that
/// dream_model supports it.
pub fn check_version(server_version: String) -> Result(Int, TreeError) {
  let digits =
    to_graphemes(server_version)
    |> take_while(fn(character) { is_ok(int.parse(character)) })
    |> concat
  use major <- try(
    int.parse(digits) |> replace_error(UnknownVersion(server_version)),
  )
  case major < oldest_version, major > newest_version {
    True, _ -> Error(VersionTooOld(server_version))
    _, True -> Error(VersionNotTested(server_version))
    False, False -> Ok(major)
  }
}

/// Parses and describes `sql` on a connection opened with `tree_options`,
/// and returns the one rewritten query that returns the statement's
/// result.
pub fn capture(
  connection: Connection,
  sql: String,
) -> Result(Captured, TreeError) {
  use description <- try(describe(connection, sql) |> map_error(QueryFailed))
  use output <- try(find_tree_text(description.notices))
  use parsed <- try(read_tree(connection, output))
  let queries = items(parsed)
  let main =
    filter(queries, fn(query) { text(get_field(query, "canSetTag")) == "true" })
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
    QueryFailed(error) -> wire.error_to_string(error)
    NoTreeNotice ->
      "PostgreSQL sent no analyzed query; the connection must use the options "
      <> tree_options
    UnreadableLines ->
      "cannot read PostgreSQL's analyzed query: its lines are not lines that PostgreSQL's format_node_dump writes"
    AmbiguousLineBreak(name) ->
      "cannot read PostgreSQL's analyzed query: PostgreSQL broke a line inside or next to the name "
      <> name
      <> ", and the text has two readings that both agree with the catalog and with the column names that PostgreSQL gives; change the name"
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

fn find_tree_text(notices: List(Notice)) -> Result(BitArray, TreeError) {
  notices
  |> filter_map(fn(notice) {
    case key_find(notice.fields, "M") {
      Ok(<<"rewritten parse tree":utf8, _:bytes>>) ->
        key_find(notice.fields, "D")
      _ -> Error(Nil)
    }
  })
  |> last
  |> replace_error(NoTreeNotice)
}

/// Undoes PostgreSQL's line breaks (`node_dump.readings`) and reads the
/// tree. When a line break has two readings that the node writer can both
/// write, each table of a reading must have the name and the column names
/// of the catalog, and each other range table entry the column names that
/// PostgreSQL gives it. Two readings that give the same tree are one
/// reading.
///
/// The names of the result columns need no check: a result column name is
/// followed by the label `:ressortgroupref` and a number (TargetEntry), so
/// a reading that splits or joins it has two values after a label, which
/// the node writer cannot write.
fn read_tree(
  connection: Connection,
  output: BitArray,
) -> Result(Node, TreeError) {
  case filter_map(readings(output), bit_array.to_string) {
    [] -> Error(UnreadableLines)
    [only] -> node.parse(only) |> map_error(UnreadableTree)
    [_, _, ..] as texts -> {
      let parsed =
        filter_map(texts, fn(reading) {
          node.parse(reading) |> result.map(fn(tree) { #(reading, tree) })
        })
      use columns <- try(relation_columns(connection, parsed))
      let agreeing =
        filter(parsed, fn(reading) {
          catalog_agrees(reading.1, columns) && entries_agree(reading.1)
        })
      case agreeing {
        [reading] -> Ok(reading.1)
        [reading, other, ..] ->
          Error(AmbiguousLineBreak(differing_token(other.0, reading.0)))
        [] -> Error(UnreadableLines)
      }
    }
  }
}

/// A table of the catalog: its name and the names of its columns, in
/// order, with an empty name for a dropped column.
type Relation {
  Relation(name: String, columns: List(String))
}

/// The name and the columns of each table of the readings, by its relid.
fn relation_columns(
  connection: Connection,
  readings: List(#(String, Node)),
) -> Result(Dict(String, Relation), TreeError) {
  let relids =
    flat_map(readings, fn(reading) {
      map(table_entries(reading.1), fn(entry) { entry.relid })
    })
    |> unique
    |> filter(fn(relid) { is_ok(int.parse(relid)) })
  case relids {
    [] -> Ok(new_dict())
    _ -> {
      use rows <- try(
        simple_query(
          connection,
          "select c.oid::text, c.relname, coalesce(a.attnum::text, ''), coalesce(case when a.attisdropped then '' else a.attname::text end, '') from pg_class c left join pg_attribute a on a.attrelid = c.oid and a.attnum > 0 where c.oid in ("
            <> join(relids, ", ")
            <> ") order by c.oid, a.attnum",
        )
        |> map_error(QueryFailed),
      )
      Ok(group_columns(rows))
    }
  }
}

/// One row of the catalog query for each column of each table, or one row
/// with an empty column number for a table with no column.
fn group_columns(rows: List(List(Option(String)))) -> Dict(String, Relation) {
  fold(rows, new_dict(), fn(relations, row) {
    let relid = cell(row, 0)
    let known = dict.get(relations, relid) |> unwrap(Relation(cell(row, 1), []))
    let columns = case cell(row, 2) {
      "" -> known.columns
      _ -> [cell(row, 3), ..known.columns]
    }
    insert(relations, relid, Relation(..known, columns:))
  })
  |> map_values(fn(_relid, relation) {
    Relation(..relation, columns: reverse(relation.columns))
  })
}

/// The column names of a table entry: the names of its alias, then the
/// names of the catalog for the columns after them. PostgreSQL keeps an
/// empty name in both lists for a dropped column (`buildRelationAliases`).
fn with_aliases(columns: List(String), alias: List(String)) -> List(String) {
  list.append(alias, drop(columns, length(alias)))
}

/// The text of a cell of a row of the catalog query. Each cell of the
/// query has a value.
fn cell(row: List(Option(String)), index: Int) -> String {
  drop(row, index)
  |> first
  |> result.map(option.unwrap(_, ""))
  |> unwrap("")
}

/// A table entry (`RANGETBLENTRY` with `rtekind` 0) of a tree.
type TableEntry {
  TableEntry(relid: String, alias: Node, eref: Node)
}

/// The table entries of a tree, at every depth.
fn table_entries(tree: Node) -> List(TableEntry) {
  case tree {
    Record(name: "RANGETBLENTRY", fields:) ->
      case text(get_field(tree, "rtekind")) {
        "0" -> [
          TableEntry(
            relid: text(get_field(tree, "relid")),
            alias: get_field(tree, "alias"),
            eref: get_field(tree, "eref"),
          ),
          ..children(fields)
        ]
        _ -> children(fields)
      }
    Record(fields:, ..) -> children(fields)
    NodeList(nodes) -> flat_map(nodes, table_entries)
    IntegerList(..) | Token(..) | Empty -> []
  }
}

fn children(fields: Dict(String, Node)) -> List(TableEntry) {
  flat_map(values(fields), table_entries)
}

/// True when each table entry of the tree has the column names of the
/// catalog, and, with no alias, the name of the table.
fn catalog_agrees(tree: Node, relations: Dict(String, Relation)) -> Bool {
  all(table_entries(tree), fn(entry) {
    let relation = dict.get(relations, entry.relid) |> unwrap(Relation("", []))
    let columns = map(items(get_field(entry.eref, "colnames")), text)
    let alias = map(items(get_field(entry.alias, "colnames")), text)
    let name = case entry.alias {
      Empty -> text(get_field(entry.eref, "aliasname")) == relation.name
      _ -> True
    }
    name && columns == with_aliases(relation.columns, alias)
  })
}

/// True when each range table entry of the tree, at every depth, has the
/// column names that PostgreSQL gives it: the names of its alias come
/// first in the names of its `eref` (`buildRelationAliases` and the other
/// functions of parse_relation.c), and the `eref` has one name for each
/// column of the entry: each result column of a subquery, each join alias
/// variable, each column type (`coltypes`) of a table function, a VALUES
/// list, a CTE or a tuplestore, and each column of each function.
fn entries_agree(tree: Node) -> Bool {
  ctes_agree(tree)
  && all(records(tree, "RANGETBLENTRY"), fn(entry) {
    let names =
      map(items(get_field(get_field(entry, "eref"), "colnames")), text)
    let alias =
      map(items(get_field(get_field(entry, "alias"), "colnames")), text)
    let counted = case column_count(entry) {
      Ok(count) -> length(names) == count
      Error(Nil) -> True
    }
    take(names, length(alias)) == alias && counted
  })
}

/// The number of columns of a range table entry, from the fields that
/// PostgreSQL keeps with it, or `Error(Nil)` for a kind whose columns the
/// entry does not count (a table: the catalog counts them).
fn column_count(entry: Node) -> Result(Int, Nil) {
  case text(get_field(entry, "rtekind")) {
    "1" ->
      Ok(
        items(get_field(get_field(entry, "subquery"), "targetList"))
        |> filter(fn(target) { text(get_field(target, "resjunk")) == "false" })
        |> length,
      )
    "2" -> Ok(length(items(get_field(entry, "joinaliasvars"))))
    "3" ->
      Ok(
        items(get_field(entry, "functions"))
        |> map(fn(function) {
          int.parse(text(get_field(function, "funccolcount"))) |> unwrap(0)
        })
        |> fold(0, fn(total, count) { total + count }),
      )
    "4" | "5" | "6" | "7" -> Ok(length(integers(get_field(entry, "coltypes"))))
    _ -> Error(Nil)
  }
}

/// The nodes named `wanted` of a tree, at every depth.
fn records(tree: Node, wanted: String) -> List(Node) {
  case tree {
    Record(name:, fields:) if name == wanted -> [
      tree,
      ..flat_map(values(fields), records(_, wanted))
    ]
    Record(fields:, ..) -> flat_map(values(fields), records(_, wanted))
    NodeList(nodes) -> flat_map(nodes, records(_, wanted))
    IntegerList(..) | Token(..) | Empty -> []
  }
}

/// True when each CTE of the tree has one column name for each of its
/// column types, with the names of its column list first
/// (`analyzeCTETargetList`).
fn ctes_agree(tree: Node) -> Bool {
  all(records(tree, "COMMONTABLEEXPR"), fn(cte) {
    let names = map(items(get_field(cte, "ctecolnames")), text)
    let alias = map(items(get_field(cte, "aliascolnames")), text)
    take(names, length(alias)) == alias
    && length(names) == length(integers(get_field(cte, "ctecoltypes")))
  })
}

/// The token of `reading` at the first byte where it differs from
/// `other`.
fn differing_token(reading: String, other: String) -> String {
  let bytes = from_string(reading)
  let position = first_difference(bytes, from_string(other), 0)
  let start = token_start(bytes, position)
  let end = token_end(bytes, position)
  slice(bytes, start, end - start)
  |> result.try(bit_array.to_string)
  |> unwrap(reading)
}

fn first_difference(first: BitArray, second: BitArray, position: Int) -> Int {
  case first, second {
    <<a, first_rest:bytes>>, <<b, second_rest:bytes>> if a == b ->
      first_difference(first_rest, second_rest, position + 1)
    _, _ -> position
  }
}

fn token_start(bytes: BitArray, position: Int) -> Int {
  case position > 0 && !is_separator(bytes, position - 1) {
    True -> token_start(bytes, position - 1)
    False -> position
  }
}

fn token_end(bytes: BitArray, position: Int) -> Int {
  case position < byte_size(bytes) && !is_separator(bytes, position) {
    True -> token_end(bytes, position + 1)
    False -> position
  }
}

/// A space or a delimiter of the node text ends a token, when no
/// backslash is before it.
fn is_separator(bytes: BitArray, position: Int) -> Bool {
  case slice(bytes, position, 1), slice(bytes, position - 1, 1) {
    _, Ok(<<92>>) -> False
    Ok(<<32>>), _
    | Ok(<<40>>), _
    | Ok(<<41>>), _
    | Ok(<<123>>), _
    | Ok(<<125>>), _
    -> True
    _, _ -> False
  }
}
