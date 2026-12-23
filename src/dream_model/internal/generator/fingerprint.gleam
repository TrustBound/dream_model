//// The schema fingerprint of a generated module: the hash of the catalog
//// facts of its tables and types.
////
//// The generated module checks the same hash at boot with
//// `boot_check.validate_schema` of dream_postgres. Both sides call
//// `boot_check.load_schema_fingerprint`, so they run the same SQL. The hash
//// catches what a description of a query cannot, such as a column that
//// lost NOT NULL.

import dream_model/internal/analysis/nullability.{
  type AnalysisError, type Analyzer, DatabaseFailed, catalog_connection,
}
import dream_postgres/boot_check.{load_schema_fingerprint}
import gleam/result.{map_error}

/// Returns the fingerprint of the tables and the types, each written as
/// `quote_ident(schema).quote_ident(name)`, for example `public.users` or
/// `public.mood`. PostgreSQL 17 and later keep the `NOT NULL` of a domain
/// as a constraint, and PostgreSQL 18 and later keep the `NOT NULL` of a
/// column as a constraint, so the hash differs between those versions.
/// Generate the modules against the major version of PostgreSQL that the
/// app uses.
pub fn compute(
  analyzer: Analyzer,
  tables: List(String),
  types: List(String),
) -> Result(String, AnalysisError) {
  load_schema_fingerprint(tables, types, catalog_connection(analyzer))
  |> map_error(DatabaseFailed)
}
