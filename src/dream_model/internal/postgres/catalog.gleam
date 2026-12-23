//// The facts from PostgreSQL's system catalogs that the NULL rules need,
//// read with parameterized queries and kept for later queries.
////
//// `load` reads the facts for the relations and functions that a query
//// uses, and for every child table and partition of those relations. The
//// NULL rules then read them with the `get_` functions and run no SQL.

import dream_errors.{type Error}
import dream_postgres/codec.{array, bool, int, text}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection}
import dream_postgres/query.{all, named, parameter, query}
import dream_postgres/row.{type Row, column, row}
import gleam/dict.{type Dict, get, has_key, insert, values}
import gleam/list.{append, filter, filter_map, find, flat_map, fold, map, unique}
import gleam/result.{try}

/// A column of a table, view or other relation.
pub type Attribute {
  Attribute(
    number: Int,
    name: String,
    not_null: Bool,
    type_oid: Int,
    /// True when the column's type is a domain.
    has_domain_type: Bool,
  )
}

/// A relation (`pg_class` row) and the rules on it.
pub type Relation {
  Relation(
    /// The schema and the name, each quoted as `quote_ident` does, for
    /// example `public.users`.
    name: String,
    /// `relkind`: `r` table, `p` partitioned table, `v` view, `m`
    /// materialized view, `f` foreign table, and so on.
    kind: String,
    attributes: List(Attribute),
    /// Every child table and partition, at any depth.
    descendants: List(Int),
    /// The column numbers that a CHECK constraint of this relation names.
    /// `0` stands for a CHECK with a whole-row reference or with no column,
    /// which can reject NULL in any column.
    check_columns: List(Int),
    /// The column numbers of the partition key of a partitioned table.
    /// `0` stands for an expression in the key, which can use any column.
    partition_key_columns: List(Int),
    /// The column numbers that a generated column is computed from.
    generated_sources: List(Int),
    /// The columns with a NOT NULL constraint that is NOT VALID
    /// (PostgreSQL 18 and newer).
    not_valid_not_null: List(String),
    /// True when a row-level BEFORE or INSTEAD OF trigger (not an internal
    /// one) is on the relation: `tgtype` has the ROW bit (1) and the BEFORE
    /// bit (2), or the ROW bit and the INSTEAD bit (64). A statement-level
    /// trigger cannot see the values of a row. The schema fingerprint of
    /// dream_postgres reads the same BEFORE ROW triggers (`tgtype & 3 = 3`).
    has_before_trigger: Bool,
    /// True when row-level security is on, or a policy has WITH CHECK.
    has_row_security: Bool,
  )
}

/// A domain type, with its base domains.
pub type Domain {
  Domain(
    /// True when the domain or one of its base domains is NOT NULL.
    not_null: Bool,
    /// True when the domain or one of its base domains has a CHECK.
    has_check: Bool,
  )
}

/// A function (`pg_proc` row).
pub type Function {
  Function(
    name: String,
    schema: String,
    /// True for a built-in length coercion function: the function of a
    /// cast from a type to the same type (`pg_cast`), such as the one that
    /// cuts a value to the length of a `varchar(n)` column. Such a
    /// function is strict, so it keeps NULL as NULL.
    is_length_coercion: Bool,
  )
}

/// The facts read so far.
pub opaque type Catalog {
  Catalog(
    version: Int,
    relations: Dict(Int, Relation),
    domains: Dict(Int, Domain),
    functions: Dict(Int, Function),
  )
}

/// Returns an empty catalog for a server of the given major version.
pub fn new(version: Int) -> Catalog {
  Catalog(
    version:,
    relations: dict.new(),
    domains: dict.new(),
    functions: dict.new(),
  )
}

/// Returns the major version of the server.
pub fn version(catalog: Catalog) -> Int {
  catalog.version
}

/// Reads the facts for the relations, functions and types that the
/// catalog does not hold yet, with every child table and partition of the
/// relations, and the domains of their columns. Of `type_oids`, only the
/// domain types get facts: `get_domain` gives `Error(Nil)` for any other
/// type.
pub fn load(
  catalog: Catalog,
  relation_oids: List(Int),
  function_oids: List(Int),
  type_oids: List(Int),
  connection: Connection,
) -> Result(Catalog, Error(PostgresError)) {
  use catalog <- try(load_relations(catalog, relation_oids, connection))
  use catalog <- try(load_domains(catalog, type_oids, connection))
  load_functions(catalog, function_oids, connection)
}

/// Returns the facts of a relation.
pub fn get_relation(catalog: Catalog, oid: Int) -> Result(Relation, Nil) {
  get(catalog.relations, oid)
}

/// Returns the facts of a domain type.
pub fn get_domain(catalog: Catalog, type_oid: Int) -> Result(Domain, Nil) {
  get(catalog.domains, type_oid)
}

/// Returns the name and schema of a function.
pub fn get_function(catalog: Catalog, oid: Int) -> Result(Function, Nil) {
  get(catalog.functions, oid)
}

/// Returns a column of a relation by its number.
pub fn get_attribute(
  relation: Relation,
  number: Int,
) -> Result(Attribute, Nil) {
  find(relation.attributes, has_attribute_number(_, number))
}

/// Returns a column of a relation by its name.
pub fn get_attribute_by_name(
  relation: Relation,
  name: String,
) -> Result(Attribute, Nil) {
  find(relation.attributes, has_attribute_name(_, name))
}

// --- Relations -------------------------------------------------------------

const family_sql =
  "with recursive family(root, oid) as (
  select c.oid, c.oid from pg_catalog.pg_class c where c.oid = any($1::oid[])
  union
  select f.root, i.inhrelid from pg_catalog.pg_inherits i
  join family f on i.inhparent = f.oid)
select root, oid from family"

const relations_sql =
  "select c.oid, c.relkind,
  exists (select 1 from pg_catalog.pg_trigger t where t.tgrelid = c.oid
    and not t.tgisinternal
    and ((t.tgtype & 3) = 3 or (t.tgtype & 65) = 65)),
  c.relrowsecurity or exists (select 1 from pg_catalog.pg_policy p
    where p.polrelid = c.oid and p.polwithcheck is not null),
  pg_catalog.quote_ident(n.nspname) || '.' || pg_catalog.quote_ident(c.relname)
from pg_catalog.pg_class c
join pg_catalog.pg_namespace n on n.oid = c.relnamespace
where c.oid = any($1::oid[])"

const attributes_sql =
  "select a.attrelid, a.attnum, a.attname, a.attnotnull, a.atttypid,
  t.typtype = 'd'
from pg_catalog.pg_attribute a join pg_catalog.pg_type t on t.oid = a.atttypid
where a.attrelid = any($1::oid[]) and a.attnum > 0 and not a.attisdropped"

/// A CHECK with no column list gives the column number 0, like a whole-row
/// reference does.
const checks_sql =
  "select c.conrelid, k.attnum
from pg_catalog.pg_constraint c,
  unnest(coalesce(nullif(c.conkey, '{}'), '{0}'::int2[])) as k(attnum)
where c.conrelid = any($1::oid[]) and c.contype = 'c'"

/// An expression in a partition key gives the column number 0.
const partition_keys_sql =
  "select p.partrelid, k.attnum
from pg_catalog.pg_partitioned_table p,
  unnest(p.partattrs::int2[]) as k(attnum)
where p.partrelid = any($1::oid[])"

/// The columns that a generated column depends on, from `pg_depend`.
const generated_sources_sql =
  "select d.adrelid, p.refobjsubid
from pg_catalog.pg_attrdef d
join pg_catalog.pg_attribute a on a.attrelid = d.adrelid and a.attnum = d.adnum
join pg_catalog.pg_depend p on p.classid = 'pg_catalog.pg_attrdef'::pg_catalog.regclass
  and p.objid = d.oid and p.refclassid = 'pg_catalog.pg_class'::pg_catalog.regclass
  and p.refobjid = d.adrelid and p.refobjsubid > 0 and p.refobjsubid <> d.adnum
where d.adrelid = any($1::oid[]) and a.attgenerated <> ''"

const not_valid_sql =
  "select c.conrelid, a.attname
from pg_catalog.pg_constraint c join pg_catalog.pg_attribute a
  on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
where c.conrelid = any($1::oid[]) and c.contype = 'n' and not c.convalidated"

fn load_relations(
  catalog: Catalog,
  oids: List(Int),
  connection: Connection,
) -> Result(Catalog, Error(PostgresError)) {
  let missing = filter(oids, is_missing_relation(_, catalog))
  use family <- try(load_catalog_rows(
    "dream_model.catalog.family",
    family_sql,
    missing,
    pair_of_integers(),
    connection,
  ))
  let new =
    map(family, get_descendant)
    |> filter(is_missing_relation(_, catalog))
    |> unique
  use pairs <- try(load_catalog_rows(
    "dream_model.catalog.family",
    family_sql,
    new,
    pair_of_integers(),
    connection,
  ))
  use relations <- try(load_catalog_rows(
    "dream_model.catalog.relations",
    relations_sql,
    new,
    relation_row(),
    connection,
  ))
  use attributes <- try(load_catalog_rows(
    "dream_model.catalog.attributes",
    attributes_sql,
    new,
    attribute_row(),
    connection,
  ))
  use checks <- try(load_catalog_rows(
    "dream_model.catalog.checks",
    checks_sql,
    new,
    pair_of_integers(),
    connection,
  ))
  use partition_keys <- try(load_catalog_rows(
    "dream_model.catalog.partition_keys",
    partition_keys_sql,
    new,
    pair_of_integers(),
    connection,
  ))
  use generated_sources <- try(load_catalog_rows(
    "dream_model.catalog.generated_sources",
    generated_sources_sql,
    new,
    pair_of_integers(),
    connection,
  ))
  use not_valid <- try(load_not_valid(catalog, new, connection))
  let relations =
    // fold supplies the catalog and row. Join the facts loaded for this group of relations.
    fold(relations, catalog.relations, fn(relations, row) {
      add_relation(
        relations,
        row,
        attributes,
        pairs,
        checks,
        partition_keys,
        generated_sources,
        not_valid,
      )
    })
  Ok(Catalog(..catalog, relations:))
}

fn load_not_valid(
  catalog: Catalog,
  oids: List(Int),
  connection: Connection,
) -> Result(List(#(Int, String)), Error(PostgresError)) {
  case catalog.version >= 18 {
    False -> Ok([])
    True ->
      load_catalog_rows(
        "dream_model.catalog.not_valid",
        not_valid_sql,
        oids,
        integer_and_text(),
        connection,
      )
  }
}

fn get_values(pairs: List(#(Int, a)), key: Int) -> List(a) {
  filter_map(pairs, find_value(_, key))
}

// --- Domains ---------------------------------------------------------------

const domains_sql =
  "with recursive chain(root, oid, not_null, base) as (
  select t.oid, t.oid, t.typnotnull, t.typbasetype from pg_catalog.pg_type t
  where t.oid = any($1::oid[]) and t.typtype = 'd'
  union all
  select c.root, t.oid, t.typnotnull, t.typbasetype from pg_catalog.pg_type t
  join chain c on t.oid = c.base where t.typtype = 'd')
select c.root, bool_or(c.not_null),
  bool_or(exists (select 1 from pg_catalog.pg_constraint k
    where k.contypid = c.oid and k.contype = 'c'))
from chain c group by c.root"

fn load_domains(
  catalog: Catalog,
  type_oids: List(Int),
  connection: Connection,
) -> Result(Catalog, Error(PostgresError)) {
  let missing =
    values(catalog.relations)
    |> flat_map(get_attributes)
    |> filter(has_domain)
    |> map(get_type_id)
    |> append(type_oids)
    |> filter(is_missing_domain(_, catalog))
    |> unique
  use rows <- try(load_catalog_rows(
    "dream_model.catalog.domains",
    domains_sql,
    missing,
    domain_row(),
    connection,
  ))
  let domains = fold(rows, catalog.domains, insert_domain)
  Ok(Catalog(..catalog, domains:))
}

// --- Functions -------------------------------------------------------------

const functions_sql =
  "select p.oid, p.proname, n.nspname,
  p.oid < 16384 and p.proisstrict and exists (
    select from pg_catalog.pg_cast c
    where c.castfunc = p.oid and c.castsource = c.casttarget
  )
from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
where p.oid = any($1::oid[])"

fn load_functions(
  catalog: Catalog,
  oids: List(Int),
  connection: Connection,
) -> Result(Catalog, Error(PostgresError)) {
  let missing = filter(oids, is_missing_function(_, catalog))
  use rows <- try(load_catalog_rows(
    "dream_model.catalog.functions",
    functions_sql,
    missing,
    function_row(),
    connection,
  ))
  let functions = fold(rows, catalog.functions, insert_function)
  Ok(Catalog(..catalog, functions:))
}

// --- Rows ------------------------------------------------------------------

/// Runs a catalog query with one parameter, an array of oids, and reads
/// its rows. Runs nothing for an empty list.
fn load_catalog_rows(
  name: String,
  sql: String,
  oids: List(Int),
  reader: Row(a),
  connection: Connection,
) -> Result(List(a), Error(PostgresError)) {
  case unique(oids) {
    [] -> Ok([])
    distinct_oids ->
      query(sql)
      |> named(name)
      |> parameter(array(int), distinct_oids)
      |> all(reader, connection)
  }
}

fn pair_of_integers() -> Row(#(Int, Int)) {
  use first <- column(int)
  use second <- column(int)
  row(#(first, second))
}

fn integer_and_text() -> Row(#(Int, String)) {
  use first <- column(int)
  use second <- column(text)
  row(#(first, second))
}

fn relation_row() -> Row(#(Int, String, Bool, Bool, String)) {
  use oid <- column(int)
  use kind <- column(text)
  use has_before_trigger <- column(bool)
  use has_row_security <- column(bool)
  use name <- column(text)
  row(#(oid, kind, has_before_trigger, has_row_security, name))
}

fn attribute_row() -> Row(#(Int, Attribute)) {
  use relation <- column(int)
  use number <- column(int)
  use name <- column(text)
  use not_null <- column(bool)
  use type_oid <- column(int)
  use has_domain_type <- column(bool)
  row(#(
    relation,
    Attribute(number:, name:, not_null:, type_oid:, has_domain_type:),
  ))
}

fn domain_row() -> Row(#(Int, Domain)) {
  use oid <- column(int)
  use not_null <- column(bool)
  use has_check <- column(bool)
  row(#(oid, Domain(not_null:, has_check:)))
}

fn function_row() -> Row(#(Int, Function)) {
  use oid <- column(int)
  use name <- column(text)
  use schema <- column(text)
  use is_length_coercion <- column(bool)
  row(#(oid, Function(name:, schema:, is_length_coercion:)))
}

fn has_attribute_number(attribute: Attribute, number) -> Bool {
  attribute.number == number
}

fn has_attribute_name(attribute: Attribute, name) -> Bool {
  attribute.name == name
}

fn is_missing_relation(oid, catalog: Catalog) -> Bool {
  !has_key(catalog.relations, oid)
}

fn get_descendant(pair: #(Int, Int)) {
  pair.1
}

fn find_attribute(attribute: #(Int, Attribute), oid) {
  case attribute.0 == oid {
    True -> Ok(attribute.1)
    False -> Error(Nil)
  }
}

fn is_descendant(descendant, oid) -> Bool {
  descendant != oid
}

fn add_relation(
  relations,
  row: #(Int, String, Bool, Bool, String),
  attributes,
  pairs,
  checks,
  partition_keys,
  generated_sources,
  not_valid,
) {
  let #(oid, kind, has_before_trigger, has_row_security, name) = row
  let relation =
    Relation(
      name:,
      kind:,
      attributes: filter_map(attributes, find_attribute(_, oid)),
      descendants: get_values(pairs, oid)
        |> filter(is_descendant(_, oid)),
      check_columns: get_values(checks, oid),
      partition_key_columns: get_values(partition_keys, oid),
      generated_sources: get_values(generated_sources, oid) |> unique,
      not_valid_not_null: get_values(not_valid, oid),
      has_before_trigger:,
      has_row_security:,
    )
  insert(relations, oid, relation)
}

fn find_value(pair: #(Int, a), key) {
  case pair.0 == key {
    True -> Ok(pair.1)
    False -> Error(Nil)
  }
}

fn get_attributes(relation: Relation) {
  relation.attributes
}

fn has_domain(attribute: Attribute) -> Bool {
  attribute.has_domain_type
}

fn get_type_id(attribute: Attribute) {
  attribute.type_oid
}

fn is_missing_domain(oid, catalog: Catalog) -> Bool {
  !has_key(catalog.domains, oid)
}

fn is_missing_function(oid, catalog: Catalog) -> Bool {
  !has_key(catalog.functions, oid)
}

fn insert_domain(domains: Dict(Int, Domain), row: #(Int, Domain)) {
  insert(domains, row.0, row.1)
}

fn insert_function(functions: Dict(Int, Function), row: #(Int, Function)) {
  insert(functions, row.0, row.1)
}
