//// The NULL rules: for each result column and each parameter of an
//// analyzed query, whether it can be NULL, and why.
////
//// The rules read PostgreSQL's rewritten query tree and the catalog facts.
//// They run no SQL.
////
//// Result columns:
////
//// - A table column takes NOT NULL from the schema, and from every child
////   table and partition that the scan reads.
//// - A table column that an outer join, a grouping set, `RETURNING old/new`
////   or `MERGE ... WHEN NOT MATCHED BY SOURCE` can make NULL is `Option`.
////   PostgreSQL's tree says which ones (`varnullingrels`).
//// - A short list of computed values is never NULL: a constant that is not
////   NULL, `count(...)`, `coalesce(...)` whose last argument is never
////   NULL, `EXISTS (...)`, `IS [NOT] NULL`, and `IS DISTINCT FROM` with a
////   built-in operator. In a query with grouping sets, such a value that is
////   equal to a grouping expression is `Option`, because the higher
////   grouping levels make it NULL.
//// - Any other computed value is `Option`.
////
//// Parameters: a parameter is `Option` only when it is stored straight
//// into a column that accepts NULL in every case (INSERT, UPDATE SET, ON
//// CONFLICT DO UPDATE SET). A built-in length coercion around the
//// parameter, such as the one of a `varchar(n)` column, keeps NULL as
//// NULL, so the store is still straight. A cast to a domain on the way,
//// or a domain type of the parameter itself, must accept NULL too. The
//// target and each of its partitions and child tables must be a table,
//// and nothing else may reject NULL in the column: a CHECK, a partition
//// key, a generated column computed from it, a row-level BEFORE trigger,
//// row-level security or a view's WITH CHECK OPTION. When a rule rewrites
//// the statement into more than one query, every parameter is required.

import dream_model/decision.{
  type ColumnReason, type Origin, type ParameterReason, AlsoUsedOutsideStore,
  BeforeTrigger, CastToDomainWithCheck, CastToNotNullDomain, CheckConstraint,
  ChildTableAllowsNull, CoalesceWithNonNullLastArgument, ColumnAllowsNull,
  ColumnIsNotNull, ColumnNotFound, ColumnUntraceable, Computed, ComputedValue,
  CountAggregate, CteNotFound, DistinctFrom, DomainCheck, DomainNotNull,
  ExistsSubquery, GeneratedColumnUsesIt, GroupingSet, JoinColumnUntraceable,
  MergeNotMatchedBySource, NonNullConstant, NotNullInEveryBranch,
  NotNullInSchema, NotNullNotValid, NullTest, OuterJoinOrGroupingSet,
  PartitionCheck, PartitionKey, PartitionNotNull, RangeResult, RecursiveCte,
  RelationKindWithoutNotNull, RelationNotTable, Required, ReturningOldNew,
  RowLevelSecurity, RuleAddsQueries, StoreColumnNotFound,
  StoredIntoNullableColumn, SystemColumn, Table, ViewCheckOption, WholeRow,
}
import dream_model/internal/postgres/catalog.{type Catalog, type Relation}
import dream_model/internal/postgres/node.{
  type Node, Empty, NodeList, Record, command, get_field, get_integer, get_item,
  get_node_name, get_range_entry, integer, integers, is_external_parameter,
  remove_locations, text,
}
import gleam/bool.{guard}
import gleam/dict.{type Dict, get, new, upsert, values}
import gleam/list.{
  all, any, append, contains, drop, filter, filter_map, find, find_map, first,
  fold, index_map, key_find, length, repeat, reverse, try_each, unique,
}
import gleam/option.{type Option}
import gleam/result.{replace_error, try, unwrap_error}
import gleam/string.{lowercase, replace}

/// What the rules decide for one result column.
pub type Traced {
  Traced(not_null: Bool, origin: Origin, reason: ColumnReason)
}

/// What the rules decide for one parameter.
pub type ParameterRule {
  ParameterRule(optional: Bool, reason: ParameterReason)
}

/// The relations, functions and types whose catalog facts the rules need.
pub type CatalogOids {
  CatalogOids(relations: List(Int), functions: List(Int), types: List(Int))
}

const command_select = "1"

const command_update = "2"

const command_insert = "3"

const command_merge = "5"

const pass_through = ["RELABELTYPE", "COERCETODOMAIN", "COLLATEEXPR"]

/// `funcformat` of a function call that is a cast: `1` an explicit cast,
/// `2` an implicit one, such as the length coercion of a `varchar(n)`
/// column.
const cast_formats = ["1", "2"]

/// The fields of the nodes of a query tree that hold a type oid: the type
/// of a constant, a parameter, a column, a cast and the other expressions.
const type_fields = [
  "consttype", "paramtype", "vartype", "resulttype", "funcresulttype",
  "opresulttype", "row_typeid", "array_typeid", "element_typeid", "casetype",
  "coalescetype", "minmaxtype", "aggtype", "wintype", "typeId",
]

// --- Parameters ------------------------------------------------------------

type Store {
  Store(
    parameter: Int,
    relation: Int,
    column: Int,
    /// The domain types that the value is cast to on its way to the
    /// column, outermost first.
    domains: List(Int),
    /// The type of the parameter, which can be a domain itself, for
    /// example in `$1::strict_text`.
    parameter_type: Int,
  )
}

// --- Entry points ----------------------------------------------------------

/// Returns the target entries of the query's result columns: the
/// non-junk entries of the target list for a SELECT, the RETURNING list
/// for any other command.
pub fn get_output_entries(query: Node) -> List(Node) {
  case command(query) == command_select {
    True ->
      node.items(get_field(query, "targetList"))
      |> filter(is_output_column)
    False -> node.items(get_field(query, "returningList"))
  }
}

/// Decides each of the first `count` result columns of the query.
pub fn walk_output_columns(
  query: Node,
  count: Int,
  catalog: Catalog,
) -> List(Traced) {
  let entries = NodeList(get_output_entries(query))
  repeat(Nil, count)
  // index_map supplies the index. Resolve this column in the current query and catalog.
  |> index_map(fn(_, index) {
    walk_output_column(query, entries, index, catalog)
  })
}

/// Decides each parameter of the query. `count` is the number of
/// parameters that Describe reported, and `queries` the number of queries
/// that rewriting gave. When a rule adds queries, they run too and can use
/// each parameter anywhere, so every parameter is required.
pub fn get_parameters(
  query: Node,
  count: Int,
  queries: Int,
  catalog: Catalog,
) -> List(ParameterRule) {
  use <- guard(
    when: queries > 1,
    return: repeat(ParameterRule(False, RuleAddsQueries(queries)), count),
  )
  let stores = get_parameter_stores(query, catalog)
  let occurrences = count_parameters(query, new())
  let has_check_option = node.items(get_field(query, "withCheckOptions")) != []
  repeat(Nil, count)
  // index_map supplies the index. Each parameter uses the facts from this statement.
  |> index_map(fn(_, index) {
    get_parameter_at(index, stores, occurrences, has_check_option, catalog)
  })
}

/// Collects the relations, aggregate functions, operator functions and
/// cast functions that the query uses, so that the catalog can load their
/// facts first.
pub fn get_catalog_oids(query: Node) -> CatalogOids {
  let found =
    collect(query, CatalogOids(relations: [], functions: [], types: []))
  CatalogOids(
    relations: unique(found.relations),
    functions: unique(found.functions),
    types: unique(found.types),
  )
}

/// Returns each type that a node of the query tree has, also a type that
/// the query names only in a cast, such as `$1::mood` or `'happy'::mood`.
/// The schema fingerprint of a generated module holds these types.
pub fn get_type_oids(query: Node) -> List(Int) {
  get_types(query, [])
  |> filter(is_valid_oid)
  |> unique
}

fn get_types(value: Node, found: List(Int)) -> List(Int) {
  let own = list.map(type_fields, get_integer(value, _))
  fold(children(value), append(own, found), get_child_types)
}

// --- Result columns --------------------------------------------------------

fn walk_output_column(
  query: Node,
  entries: Node,
  index: Int,
  catalog: Catalog,
) -> Traced {
  case get_field(query, "setOperations") {
    Empty ->
      trace(get_field(get_item(entries, index), "expr"), [query], catalog)
    operations ->
      walk_set_operation(query, operations, index + 1, [query], catalog)
  }
}

fn has_grouping_sets(query: Node) -> Bool {
  node.items(get_field(query, "groupingSets")) != []
}

/// Traces output column `number` (from 1) of a query.
fn walk_column(
  query: Node,
  number: Int,
  stack: List(Node),
  catalog: Catalog,
) -> Traced {
  case get_field(query, "setOperations") {
    Empty -> walk_column_entry(query, number, stack, catalog)
    operations ->
      walk_set_operation(query, operations, number, [query, ..stack], catalog)
  }
}

fn walk_column_entry(
  query: Node,
  number: Int,
  stack: List(Node),
  catalog: Catalog,
) -> Traced {
  let entries = get_selection(query)
  let entry = find(entries, has_column_number(_, number))
  case entry {
    Ok(entry) -> trace(get_field(entry, "expr"), [query, ..stack], catalog)
    Error(Nil) -> Traced(False, Computed, ColumnUntraceable)
  }
}

fn walk_set_operation(
  query: Node,
  operation: Node,
  number: Int,
  stack: List(Node),
  catalog: Catalog,
) -> Traced {
  case get_node_name(operation) {
    "RANGETBLREF" -> {
      let entry = get_range_entry(query, get_integer(operation, "rtindex"))
      walk_column(get_field(entry, "subquery"), number, stack, catalog)
    }
    _ -> {
      let left =
        walk_set_operation(
          query,
          get_field(operation, "larg"),
          number,
          stack,
          catalog,
        )
      let right =
        walk_set_operation(
          query,
          get_field(operation, "rarg"),
          number,
          stack,
          catalog,
        )
      join_branches(left, right)
    }
  }
}

fn join_branches(left: Traced, right: Traced) -> Traced {
  let origin = case left.origin, right.origin {
    Table, Table -> Table
    _, _ -> Computed
  }
  join_origin(left, right, origin)
}

/// Decides an expression evaluated in the first query of `stack`. The rest
/// of the stack holds the outer queries, for outer references.
fn trace(expression: Node, stack: List(Node), catalog: Catalog) -> Traced {
  let name = get_node_name(expression)
  get_expression_trace(name, expression, stack, catalog)
}

// --- Computed values -------------------------------------------------------

fn walk_computed(
  expression: Node,
  name: String,
  stack: List(Node),
  catalog: Catalog,
) -> Traced {
  let proven = get_computed_path(name, expression, catalog, stack)
  case proven {
    Ok(proof) -> validate_grouping(expression, stack, proof)
    Error(Nil) -> Traced(False, Computed, ComputedValue(lowercase(name)))
  }
}

fn is_last_argument_not_null(
  expression: Node,
  stack: List(Node),
  catalog: Catalog,
) -> Bool {
  let last =
    node.items(get_field(expression, "args"))
    |> list.last
    |> result.unwrap(Empty)
  trace(last, stack, catalog).not_null
}

fn prove(holds: Bool, proof: ColumnReason) -> Result(ColumnReason, Nil) {
  case holds {
    True -> Ok(proof)
    False -> Error(Nil)
  }
}

fn is_function(catalog: Catalog, oid: Node, name: String) -> Bool {
  catalog.get_function(catalog, integer(oid) |> result.unwrap(0))
  |> result.map(is_named_function(_, name))
  |> result.unwrap(False)
}

fn is_built_in(catalog: Catalog, oid: Node) -> Bool {
  catalog.get_function(catalog, integer(oid) |> result.unwrap(0))
  |> result.map(is_catalog_function)
  |> result.unwrap(False)
}

/// In a query with grouping sets, the higher grouping levels make each
/// grouping expression NULL. PostgreSQL 16 and 17 do not mark this in the
/// tree, and the planner also replaces any expression equal to a grouping
/// expression with the grouped value. So a proven value that is equal to a
/// grouping expression of its query can be NULL.
fn validate_grouping(
  expression: Node,
  stack: List(Node),
  proof: ColumnReason,
) -> Traced {
  let query = first(stack) |> result.unwrap(Empty)
  case is_grouping_expression(query, expression) {
    True -> Traced(False, Computed, GroupingSet)
    False -> Traced(True, Computed, proof)
  }
}

fn is_grouping_expression(query: Node, expression: Node) -> Bool {
  use <- guard(when: !has_grouping_sets(query), return: False)
  let references =
    node.items(get_field(query, "groupClause"))
    |> list.map(get_integer(_, "tleSortGroupRef"))
  let compared = comparable(expression)
  node.items(get_field(query, "targetList"))
  |> filter(has_grouping_reference(_, references))
  |> any(matches_grouping_expression(_, compared))
}

fn comparable(expression: Node) -> Node {
  case contains(pass_through, get_node_name(expression)) {
    True -> comparable(get_field(expression, "arg"))
    False -> remove_locations(expression)
  }
}

// --- Variables -------------------------------------------------------------

fn walk_variable(
  variable: Node,
  stack: List(Node),
  catalog: Catalog,
) -> Traced {
  let levels_up = get_integer(variable, "varlevelsup")
  let rest = drop(stack, levels_up)
  let owner = first(rest) |> result.unwrap(Empty)
  let entry = get_range_entry(owner, get_integer(variable, "varno"))
  let resolved =
    resolve(entry, get_integer(variable, "varattno"), rest, catalog)
  let can_be_emptied = integers(get_field(variable, "varnullingrels")) != []
  use <- guard(
    when: can_be_emptied,
    return: Traced(False, resolved.origin, OuterJoinOrGroupingSet),
  )
  use <- guard(
    when: is_missing_returning_row(variable, owner),
    return: Traced(False, resolved.origin, ReturningOldNew),
  )
  use <- guard(
    when: is_merge_source_without_match(variable, owner, levels_up),
    return: Traced(False, resolved.origin, MergeNotMatchedBySource),
  )
  use <- guard(
    when: has_grouping_sets(owner),
    return: Traced(False, resolved.origin, GroupingSet),
  )
  resolved
}

/// `RETURNING old.x` exists for UPDATE and DELETE; `RETURNING new.x`
/// exists for UPDATE and for an INSERT without ON CONFLICT.
fn is_missing_returning_row(variable: Node, owner: Node) -> Bool {
  let returning = text(get_field(variable, "varreturningtype"))
  let present = is_missing_row(returning, owner)
  !present
}

fn is_merge_source_without_match(
  variable: Node,
  owner: Node,
  levels_up: Int,
) -> Bool {
  let not_matched_by_source =
    node.items(get_field(owner, "mergeActionList"))
    |> any(is_unmatched_source)
  is_merge_source_variable(owner, levels_up, variable) && not_matched_by_source
}

fn resolve(
  entry: Node,
  column: Int,
  rest: List(Node),
  catalog: Catalog,
) -> Traced {
  case text(get_field(entry, "rtekind")) {
    "0" -> find_relation(entry, column, catalog)
    "1" -> walk_column(get_field(entry, "subquery"), column, rest, catalog)
    "2" -> find_join(entry, column, rest, catalog)
    "6" -> find_cte(entry, column, rest, catalog)
    "9" ->
      get_field(entry, "groupexprs")
      |> get_item(column - 1)
      |> trace(rest, catalog)
    kind -> Traced(False, Computed, RangeResult(get_range_kind_name(kind)))
  }
}

fn get_range_kind_name(kind: String) -> String {
  [
    #("3", "function"),
    #("4", "tablefunc"),
    #("5", "values"),
    #("7", "tuplestore"),
    #("8", "result"),
  ]
  |> key_find(kind)
  |> result.unwrap("unknown")
}

fn find_relation(entry: Node, column: Int, catalog: Catalog) -> Traced {
  let oid = get_integer(entry, "relid")
  let relation = catalog.get_relation(catalog, oid)
  let kind = result.map(relation, get_relation_kind)
  find_column_reference(kind, column, entry, catalog, oid)
}

/// Whether a stored table column is NOT NULL in the table and in every
/// child table that a scan of the table reads, with no NOT VALID NOT NULL
/// constraint.
fn get_column_nullability(
  catalog: Catalog,
  oid: Int,
  column: Int,
  inherits: Bool,
) -> #(Bool, ColumnReason) {
  let found = {
    use relation <- try(catalog.get_relation(catalog, oid))
    use attribute <- try(catalog.get_attribute(relation, column))
    Ok(#(relation, attribute))
  }
  get_relation_column(found, oid, inherits, catalog)
}

/// A scan of a table with `inh` reads every child table and partition too.
/// Each of them must be a table: a foreign table does not enforce NOT
/// NULL.
fn get_scanned_tables(
  oid: Int,
  relation: Relation,
  inherits: Bool,
) -> List(Int) {
  case inherits {
    True -> [oid, ..relation.descendants]
    False -> [oid]
  }
}

fn validate_table_column(
  catalog: Catalog,
  oid: Int,
  name: String,
) -> Result(Nil, ColumnReason) {
  let found = {
    use relation <- try(catalog.get_relation(catalog, oid))
    use attribute <- try(catalog.get_attribute_by_name(relation, name))
    Ok(#(relation, attribute))
  }
  validate_table_match(found, name)
}

fn find_join(
  entry: Node,
  column: Int,
  rest: List(Node),
  catalog: Catalog,
) -> Traced {
  case get_item(get_field(entry, "joinaliasvars"), column - 1) {
    Empty -> Traced(False, Computed, JoinColumnUntraceable)
    alias -> trace(alias, rest, catalog)
  }
}

fn find_cte(
  entry: Node,
  column: Int,
  rest: List(Node),
  catalog: Catalog,
) -> Traced {
  let levels_up = get_integer(entry, "ctelevelsup")
  let owner_and_outer = drop(rest, levels_up)
  let owner = first(owner_and_outer) |> result.unwrap(Empty)
  let name = get_cte_name(get_field(entry, "ctename"))
  let matching =
    node.items(get_field(owner, "cteList"))
    |> filter(matches_cte_name(_, name))
  case matching {
    [cte] -> walk_cte(cte, column, owner_and_outer, catalog)
    _ -> Traced(False, Computed, CteNotFound)
  }
}

/// PostgreSQL breaks the tree text into lines at spaces, also at an
/// escaped space inside a name, so a CTE name can come with a newline in
/// place of a space. Names are compared with newlines as spaces; two CTEs
/// that match the same name are not traced.
fn get_cte_name(name: Node) -> String {
  replace(text(name), "\n", " ")
}

fn walk_cte(
  cte: Node,
  column: Int,
  owner_and_outer: List(Node),
  catalog: Catalog,
) -> Traced {
  case text(get_field(cte, "cterecursive")) {
    "true" -> Traced(False, Computed, RecursiveCte)
    _ ->
      walk_column(get_field(cte, "ctequery"), column, owner_and_outer, catalog)
  }
}

/// The parameters that are stored straight into a column: the whole value
/// of an INSERT or UPDATE target entry, or of an ON CONFLICT DO UPDATE SET
/// entry, is the parameter, also inside a built-in length coercion.
fn get_parameter_stores(query: Node, catalog: Catalog) -> List(Store) {
  let target = get_integer(query, "resultRelation")
  let is_store_command = has_parameter_stores(query)
  use <- guard(when: target < 1 || !is_store_command, return: [])
  let relation = get_integer(get_range_entry(query, target), "relid")
  let conflict_entries =
    get_field(get_field(query, "onConflict"), "onConflictSet")
  append(
    node.items(get_field(query, "targetList")),
    node.items(conflict_entries),
  )
  |> filter_map(find_store(_, catalog, relation))
}

/// The value of a store without the nodes that keep NULL as NULL: the
/// pass-through nodes, and a built-in length coercion. Also returns the
/// domain types of the casts on the way (`COERCETODOMAIN`), innermost
/// first: a domain can reject NULL.
fn get_stored_value(
  expression: Node,
  domains: List(Int),
  catalog: Catalog,
) -> #(Node, List(Int)) {
  let name = get_node_name(expression)
  let domains = case name == "COERCETODOMAIN" {
    True -> [get_integer(expression, "resulttype"), ..domains]
    False -> domains
  }
  get_store_expression(name, expression, catalog, domains)
}

/// A call of a built-in length coercion function as a cast, whose
/// arguments after the value (the length and the explicit flag) are
/// constants that are not NULL. The catalog says which functions are
/// length coercions: the functions of a cast from a type to itself.
fn is_length_coercion(expression: Node, catalog: Catalog) -> Bool {
  let is_cast = has_length_input(expression)
  let is_coercion_function =
    catalog.get_function(catalog, get_integer(expression, "funcid"))
    |> result.map(is_length_conversion)
    |> result.unwrap(False)
  let has_constant_modifiers =
    node.items(get_field(expression, "args"))
    |> drop(1)
    |> all(is_constant_not_null)
  is_coercion_cast(is_cast, is_coercion_function) && has_constant_modifiers
}

fn is_constant_not_null(value: Node) -> Bool {
  get_node_name(value) == "CONST"
  && text(get_field(value, "constisnull")) == "false"
}

/// Counts every use of each external parameter in the whole tree.
fn count_parameters(value: Node, counts: Dict(Int, Int)) -> Dict(Int, Int) {
  let counts = case is_external_parameter(value) {
    True -> upsert(counts, get_integer(value, "paramid"), count_next)
    False -> counts
  }
  fold(children(value), counts, count_child_parameters)
}

fn option_to_int(count: Option(Int)) -> Int {
  option.unwrap(count, 0)
}

fn get_parameter(
  position: Int,
  stores: List(Store),
  occurrences: Dict(Int, Int),
  has_check_option: Bool,
  catalog: Catalog,
) -> ParameterRule {
  let own_stores = filter(stores, has_parameter_number(_, position))
  let uses = get(occurrences, position) |> result.unwrap(0)
  get_parameter_source(own_stores, uses, catalog, has_check_option)
}

fn refusal_to_rule(refusal: Result(ParameterReason, Nil)) -> ParameterRule {
  case refusal {
    Ok(why) -> ParameterRule(False, why)
    Error(Nil) -> ParameterRule(True, StoredIntoNullableColumn)
  }
}

fn result_to_refusal(
  accepted: Result(Nil, ParameterReason),
) -> Result(ParameterReason, Nil) {
  case accepted {
    Ok(Nil) -> Error(Nil)
    Error(why) -> Ok(why)
  }
}

/// Whether storing NULL into the column can never fail because of a
/// declared rule. `has_check_option` is True when the statement writes
/// through a view WITH CHECK OPTION.
fn validate_null_argument(
  catalog: Catalog,
  store: Store,
  has_check_option: Bool,
) -> Result(Nil, ParameterReason) {
  use relation <- try(
    catalog.get_relation(catalog, store.relation)
    |> replace_error(StoreColumnNotFound),
  )
  use attribute <- try(
    catalog.get_attribute(relation, store.column)
    |> replace_error(StoreColumnNotFound),
  )
  use Nil <- try(validate_table_kind(relation))
  use <- guard(when: attribute.not_null, return: Error(ColumnIsNotNull))
  use Nil <- try(validate_domain(catalog, attribute))
  use Nil <- try(validate_cast_domains(catalog, store))
  use <- guard(
    when: has_column_name(relation.check_columns, store.column),
    return: Error(CheckConstraint),
  )
  let family =
    [store.relation, ..relation.descendants]
    |> filter_map(catalog.get_relation(catalog, _))
  use Nil <- try(try_each(family, validate_family_member(_, attribute.name)))
  use <- guard(
    when: any(family, has_before_trigger),
    return: Error(BeforeTrigger),
  )
  use <- guard(
    when: any(family, has_row_security),
    return: Error(RowLevelSecurity),
  )
  validate_support(has_check_option, ViewCheckOption)
}

/// Only a table (`r`) or a partitioned table (`p`) enforces the rules that
/// the catalog shows. A view that a statement writes has an INSTEAD OF
/// trigger, and a foreign table leaves the rules to its server.
fn validate_table_kind(relation: Relation) -> Result(Nil, ParameterReason) {
  case relation.kind {
    "r" | "p" -> Ok(Nil)
    kind -> Error(RelationNotTable(kind))
  }
}

/// A CHECK names a column when its list holds the column number, or 0,
/// which stands for a whole-row reference or a CHECK without a column.
fn has_column_name(columns: List(Int), column: Int) -> Bool {
  contains(columns, column) || contains(columns, 0)
}

/// Each domain that the value is cast to, and the parameter's own type
/// when it is a domain, must accept NULL. A cast domain whose facts are
/// missing counts as NOT NULL. The catalog holds facts for every domain
/// type of the query, so a parameter type without facts is not a domain.
fn validate_cast_domains(
  catalog: Catalog,
  store: Store,
) -> Result(Nil, ParameterReason) {
  use Nil <- try(try_each(store.domains, load_domain(_, catalog)))
  catalog.get_domain(catalog, store.parameter_type)
  |> result.map(validate_cast_domain_rules)
  |> result.unwrap(Ok(Nil))
}

fn validate_cast_domain_rules(
  domain: catalog.Domain,
) -> Result(Nil, ParameterReason) {
  use <- guard(when: domain.not_null, return: Error(CastToNotNullDomain))
  validate_support(domain.has_check, CastToDomainWithCheck)
}

/// A domain whose facts are missing counts as NOT NULL, so the parameter
/// stays required.
fn validate_domain(
  catalog: Catalog,
  attribute: catalog.Attribute,
) -> Result(Nil, ParameterReason) {
  use <- guard(when: !attribute.has_domain_type, return: Ok(Nil))
  catalog.get_domain(catalog, attribute.type_oid)
  |> result.map(validate_domain_rules)
  |> result.unwrap(Error(DomainNotNull))
}

fn validate_domain_rules(
  domain: catalog.Domain,
) -> Result(Nil, ParameterReason) {
  use <- guard(when: domain.not_null, return: Error(DomainNotNull))
  validate_support(domain.has_check, DomainCheck)
}

fn validate_support(refused: Bool, why: a) -> Result(Nil, a) {
  case refused {
    True -> Error(why)
    False -> Ok(Nil)
  }
}

/// Each child table and partition must be a table. One without the
/// column has nothing more to check.
fn validate_family_member(
  member: Relation,
  name: String,
) -> Result(Nil, ParameterReason) {
  use Nil <- try(validate_table_kind(member))
  catalog.get_attribute_by_name(member, name)
  |> result.map(validate_member_column(member, _))
  |> result.unwrap(Ok(Nil))
}

fn validate_member_column(
  member: Relation,
  attribute: catalog.Attribute,
) -> Result(Nil, ParameterReason) {
  use <- guard(when: attribute.not_null, return: Error(PartitionNotNull))
  use <- guard(
    when: has_column_name(member.check_columns, attribute.number),
    return: Error(PartitionCheck),
  )
  use <- guard(
    when: has_column_name(member.partition_key_columns, attribute.number),
    return: Error(PartitionKey),
  )
  validate_support(
    contains(member.generated_sources, attribute.number),
    GeneratedColumnUsesIt,
  )
}

// --- Tree walking ----------------------------------------------------------

fn collect(value: Node, found: CatalogOids) -> CatalogOids {
  let found = get_oid(value, found)
  fold(children(value), found, collect_child_oids)
}

/// A view that a query reads is a subquery range (`rtekind` 1) that keeps
/// the view's `relid` on PostgreSQL 16 and newer. It is collected too, so
/// that the schema fingerprint holds the view's definition.
fn get_oid(value: Node, found: CatalogOids) -> CatalogOids {
  let kind = text(get_field(value, "rtekind"))
  let relation = get_integer(value, "relid")
  get_relation_oid(value, kind, found, relation)
}

/// A function call that is a cast can be a length coercion, which the
/// parameter rules look up.
fn get_cast_function(value: Node, found: CatalogOids) -> CatalogOids {
  let format = text(get_field(value, "funcformat"))
  case contains(cast_formats, format) {
    True ->
      CatalogOids(..found, functions: [
        get_integer(value, "funcid"),
        ..found.functions
      ])
    False -> found
  }
}

fn children(value: Node) -> List(Node) {
  case value {
    Record(fields:, ..) -> values(fields)
    NodeList(items) -> items
    _ -> []
  }
}

fn is_output_column(entry) -> Bool {
  text(get_field(entry, "resjunk")) == "false"
}

fn get_parameter_at(index, stores, occurrences, has_check_option, catalog) {
  get_parameter(index + 1, stores, occurrences, has_check_option, catalog)
}

fn is_valid_oid(oid) -> Bool {
  oid > 0
}

fn has_column_number(entry, number) -> Bool {
  get_integer(entry, "resno") == number
}

fn is_named_function(function: catalog.Function, name) -> Bool {
  function.schema == "pg_catalog" && function.name == name
}

fn is_catalog_function(function: catalog.Function) -> Bool {
  function.schema == "pg_catalog"
}

fn has_grouping_reference(entry, references) -> Bool {
  contains(references, get_integer(entry, "ressortgroupref"))
}

fn matches_grouping_expression(entry, compared) {
  comparable(get_field(entry, "expr")) == compared
}

fn is_unmatched_source(action) -> Bool {
  text(get_field(action, "matchKind")) == "1"
}

fn get_relation_kind(relation: Relation) {
  relation.kind
}

fn matches_cte_name(cte, name) {
  get_cte_name(get_field(cte, "ctename")) == name
}

fn find_store(entry, catalog, relation) {
  let #(value, domains) =
    get_stored_value(get_field(entry, "expr"), [], catalog)
  case is_external_parameter(value) {
    True ->
      Ok(Store(
        parameter: get_integer(value, "paramid"),
        relation:,
        column: get_integer(entry, "resno"),
        domains: reverse(domains),
        parameter_type: get_integer(value, "paramtype"),
      ))
    False -> Error(Nil)
  }
}

fn is_length_conversion(function: catalog.Function) -> Bool {
  function.is_length_coercion
}

fn count_next(count) {
  option_to_int(count) + 1
}

fn has_parameter_number(store: Store, position) -> Bool {
  store.parameter == position
}

fn validate_store(store, catalog, has_check_option) {
  validate_null_argument(catalog, store, has_check_option)
  |> result_to_refusal
}

fn has_before_trigger(member: Relation) -> Bool {
  member.has_before_trigger
}

fn has_row_security(member: Relation) -> Bool {
  member.has_row_security
}

fn load_domain(oid, catalog) {
  catalog.get_domain(catalog, oid)
  |> result.map(validate_cast_domain_rules)
  |> result.unwrap(Error(CastToNotNullDomain))
}

fn get_selection(query: Node) -> List(Node) {
  case command(query) == command_select {
    True -> node.items(get_field(query, "targetList"))
    False -> get_output_entries(query)
  }
}

fn join_origin(left: Traced, right: Traced, origin: Origin) -> Traced {
  case left.not_null, right.not_null {
    True, True -> Traced(True, origin, NotNullInEveryBranch)
    False, _ -> Traced(False, origin, left.reason)
    True, False -> Traced(False, origin, right.reason)
  }
}

fn get_expression_trace(
  name: String,
  expression: Node,
  stack: List(Node),
  catalog: Catalog,
) -> Traced {
  case contains(pass_through, name), name {
    True, _ -> trace(get_field(expression, "arg"), stack, catalog)
    False, "VAR" -> walk_variable(expression, stack, catalog)
    False, _ -> walk_computed(expression, name, stack, catalog)
  }
}

fn get_computed_path(
  name: String,
  expression: Node,
  catalog: Catalog,
  stack: List(Node),
) -> Result(ColumnReason, Nil) {
  case name {
    "CONST" ->
      prove(
        text(get_field(expression, "constisnull")) == "false",
        NonNullConstant,
      )
    "AGGREF" ->
      prove(
        is_function(catalog, get_field(expression, "aggfnoid"), "count"),
        CountAggregate,
      )
    "SUBLINK" ->
      prove(text(get_field(expression, "subLinkType")) == "0", ExistsSubquery)
    "NULLTEST" -> Ok(NullTest)
    "DISTINCTEXPR" ->
      prove(
        is_built_in(catalog, get_field(expression, "opfuncid")),
        DistinctFrom,
      )
    "COALESCEEXPR" ->
      prove(
        is_last_argument_not_null(expression, stack, catalog),
        CoalesceWithNonNullLastArgument,
      )
    _ -> Error(Nil)
  }
}

fn is_missing_row(returning: String, owner: Node) -> Bool {
  case returning, command(owner) {
    "", _ | "0", _ -> True
    _, "2" -> True
    "1", "4" -> True
    "2", "3" -> get_node_name(get_field(owner, "onConflict")) == ""
    _, _ -> False
  }
}

fn is_merge_source_variable(
  owner: Node,
  levels_up: Int,
  variable: Node,
) -> Bool {
  is_current_merge(owner, levels_up)
  && text(get_field(variable, "varno"))
  != text(get_field(owner, "resultRelation"))
}

fn find_column_reference(
  kind,
  column: Int,
  entry: Node,
  catalog: Catalog,
  oid: Int,
) -> Traced {
  case column, kind {
    0, _ -> Traced(False, Computed, WholeRow)
    _, _ if column < 0 -> Traced(True, Table, SystemColumn)
    _, Ok("r") | _, Ok("p") -> get_column_trace(entry, catalog, oid, column)
    _, Ok(kind) -> Traced(False, Table, RelationKindWithoutNotNull(kind))
    _, Error(Nil) -> Traced(False, Table, ColumnNotFound)
  }
}

fn get_relation_column(
  found: Result(#(Relation, catalog.Attribute), Nil),
  oid: Int,
  inherits: Bool,
  catalog: Catalog,
) -> #(Bool, ColumnReason) {
  case found {
    Error(Nil) -> #(False, ColumnNotFound)
    Ok(#(_, attribute)) if !attribute.not_null -> #(False, ColumnAllowsNull)
    Ok(#(relation, attribute)) ->
      get_checked_column(oid, relation, inherits, catalog, attribute)
  }
}

fn validate_table_match(
  found: Result(#(Relation, catalog.Attribute), Nil),
  name: String,
) -> Result(Nil, ColumnReason) {
  case found {
    Ok(#(relation, _)) if relation.kind != "r" && relation.kind != "p" ->
      Error(RelationKindWithoutNotNull(relation.kind))
    Ok(#(relation, attribute)) if attribute.not_null ->
      validate_support(
        contains(relation.not_valid_not_null, name),
        NotNullNotValid,
      )
    _ -> Error(ChildTableAllowsNull)
  }
}

fn has_parameter_stores(query: Node) -> Bool {
  command(query) == command_insert || command(query) == command_update
}

fn get_store_expression(
  name: String,
  expression: Node,
  catalog: Catalog,
  domains: List(Int),
) -> #(Node, List(Int)) {
  case contains(pass_through, name), is_length_coercion(expression, catalog) {
    True, _ -> get_stored_value(get_field(expression, "arg"), domains, catalog)
    False, True ->
      get_stored_value(
        get_item(get_field(expression, "args"), 0),
        domains,
        catalog,
      )
    False, False -> #(expression, domains)
  }
}

fn has_length_input(expression: Node) -> Bool {
  get_node_name(expression) == "FUNCEXPR"
  && contains(cast_formats, text(get_field(expression, "funcformat")))
}

fn get_parameter_source(
  own_stores: List(Store),
  uses: Int,
  catalog: Catalog,
  has_check_option: Bool,
) -> ParameterRule {
  case own_stores, length(own_stores) == uses {
    [], _ -> ParameterRule(False, Required)
    _, False -> ParameterRule(False, AlsoUsedOutsideStore)
    _, True ->
      find_map(own_stores, validate_store(_, catalog, has_check_option))
      |> refusal_to_rule
  }
}

fn get_relation_oid(
  value: Node,
  kind: String,
  found: CatalogOids,
  relation: Int,
) -> CatalogOids {
  case get_node_name(value), kind {
    "RANGETBLENTRY", "0" ->
      CatalogOids(..found, relations: [relation, ..found.relations])
    "RANGETBLENTRY", "1" if relation > 0 ->
      CatalogOids(..found, relations: [relation, ..found.relations])
    "PARAM", _ ->
      CatalogOids(..found, types: [
        get_integer(value, "paramtype"),
        ..found.types
      ])
    "COERCETODOMAIN", _ ->
      CatalogOids(..found, types: [
        get_integer(value, "resulttype"),
        ..found.types
      ])
    "AGGREF", _ ->
      CatalogOids(..found, functions: [
        get_integer(value, "aggfnoid"),
        ..found.functions
      ])
    "DISTINCTEXPR", _ ->
      CatalogOids(..found, functions: [
        get_integer(value, "opfuncid"),
        ..found.functions
      ])
    "FUNCEXPR", _ -> get_cast_function(value, found)
    _, _ -> found
  }
}

fn is_coercion_cast(is_cast: Bool, is_coercion_function: Bool) -> Bool {
  is_cast && is_coercion_function
}

fn is_current_merge(owner: Node, levels_up: Int) -> Bool {
  command(owner) == command_merge && levels_up == 0
}

fn get_column_trace(
  entry: Node,
  catalog: Catalog,
  oid: Int,
  column: Int,
) -> Traced {
  let inherits = text(get_field(entry, "inh")) == "true"
  let #(not_null, why) = get_column_nullability(catalog, oid, column, inherits)
  Traced(not_null, Table, why)
}

fn get_checked_column(
  oid: Int,
  relation: Relation,
  inherits: Bool,
  catalog: Catalog,
  attribute: catalog.Attribute,
) -> #(Bool, ColumnReason) {
  let checked =
    get_scanned_tables(oid, relation, inherits)
    |> try_each(validate_table_column(catalog, _, attribute.name))
  #(checked == Ok(Nil), unwrap_error(checked, NotNullInSchema))
}

fn get_child_types(found: List(Int), child: Node) {
  get_types(child, found)
}

fn count_child_parameters(counts: Dict(Int, Int), child: Node) {
  count_parameters(child, counts)
}

fn collect_child_oids(found: CatalogOids, child: Node) {
  collect(child, found)
}
