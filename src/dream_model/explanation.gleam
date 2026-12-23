//// Read-only SQL explanations for editors and tools. A session uses the
//// same PostgreSQL analysis as the generator. It never executes the SQL
//// statement or reads or writes model files. Use a trusted project database
//// with the same search path as the application.
////
//// Start a fresh session after a schema change. The session caches schema
//// facts between calls. Use it from one process and close it on completion.

import dream_errors.{type Error, Failed, Invalid, map_cause}
import dream_model/decision.{type Column, type HintError, type Parameter}
import dream_model/internal/analysis/nullability.{
  type AnalysisError, type Analyzer, ColumnCountMismatch, DatabaseFailed,
  HintsRefused, TreeFailed, analyze, close, connect, error_to_string, version,
}
import dream_model/internal/postgres/node.{
  NotAnInteger, UnexpectedEnd, UnexpectedToken,
}
import dream_model/internal/postgres/tree.{
  NoTreeNotice, QueryFailed, UnknownVersion, UnreadableLines, UnreadableTree,
  VersionNotTested, VersionTooOld, WrongQueryCount,
}
import dream_postgres/error.{type PostgresError}
import gleam/result.{map, map_error}

/// The connections and cached schema facts for one database.
pub opaque type Session {
  /// Use `start_session` to start one.
  Session(analyzer: Analyzer)
}

/// The shape and NULL decisions of one PostgreSQL statement.
pub type Analysis {
  /// Columns follow result order. Parameters follow placeholder order.
  /// Relations include partitions. Written relations are the potential
  /// targets of data changes, including changes in a CTE.
  Analysis(
    postgres_version: Int,
    columns: List(Column),
    parameters: List(Parameter),
    relations: List(String),
    written_relations: List(String),
  )
}

/// The reason an explanation failed. Match on the cause returned by
/// `dream_errors.get_cause`. The message is for developers and logs.
pub type AnalysisErrorCause {
  /// A PostgreSQL error, including its SQLSTATE and source position when supplied.
  DatabaseError(error: PostgresError)
  /// The server predates the supported range. `version` is its version string.
  ServerTooOld(version: String)
  /// The server is newer than the tested range. `version` is its version string.
  ServerTooNew(version: String)
  /// The reported `version` did not start with a readable major number.
  UnreadableVersion(version: String)
  /// PostgreSQL returned a different field count for the same statement.
  ColumnMismatch(expected: Int, actual: Int)
  /// One or more SQL hints contradict the schema or the statement.
  RejectedHints(errors: List(HintError))
  /// The server omitted the notice that describes the rewritten query.
  MissingQueryNotice
  /// The lines in the notice do not follow the PostgreSQL output format.
  MalformedQueryNotice
  /// The query description ended before the current item was complete.
  IncompleteQueryNotice
  /// The server sent `token` where it could not occur in a query description.
  UnexpectedQueryToken(token: String)
  /// The server sent `token` where the description required an integer.
  InvalidQueryInteger(token: String)
  /// Of `total` rewritten queries, `returning` produce the statement result.
  /// Model needs exactly one result query.
  QueryCountMismatch(total: Int, returning: Int)
}

/// Connects to the database at `url`.
///
/// Returns a session or the database or version error that prevented setup.
/// Close the returned session on both success and failure of later requests.
///
/// ### Connect to a project database <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/test/snippets/explanations/open.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_model/explanation.{start_session}
///
/// pub fn connect_to_project(database_url) {
///   start_session(database_url)
/// }
/// ```
pub fn start_session(
  url: String,
) -> Result(Session, Error(AnalysisErrorCause)) {
  connect(url) |> map(Session) |> map_error(to_dream_error)
}

/// Reads one SQL statement, including any leading NULL hints.
///
/// Returns its analysis and a session with updated schema facts. A database
/// error, rejected hint or invalid response gives a typed cause. On failure
/// the original session remains available for cleanup.
///
/// ### Explain a query without running it <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/test/snippets/explanations/query.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_model/explanation.{load_explanation, start_session, stop_session}
/// import gleam/result.{map, try}
///
/// pub fn explain_posts(database_url) {
///   use session <- try(start_session(database_url))
///   let found =
///     load_explanation(
///       "select u.email, p.title from users u left join posts p on p.user_id = u.id",
///       session,
///     )
///   stop_session(session)
///   map(found, fn(pair) { pair.0.columns })
/// }
/// ```
pub fn load_explanation(
  sql: String,
  session: Session,
) -> Result(#(Analysis, Session), Error(AnalysisErrorCause)) {
  analyze(session.analyzer, sql)
  |> map(get_explanation)
  |> map_error(to_dream_error)
}

/// Closes both connections. Closing the original session also closes any
/// updated copy returned by `load_explanation`.
///
/// ### Release the database connections <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/test/snippets/explanations/close.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_model/explanation.{stop_session}
///
/// pub fn disconnect_from_project(session) {
///   stop_session(session)
/// }
/// ```
pub fn stop_session(session: Session) -> Nil {
  close(session.analyzer)
}

fn get_explanation(
  pair: #(nullability.Analysis, Analyzer),
) -> #(Analysis, Session) {
  let #(facts, analyzer) = pair
  #(
    Analysis(
      version(analyzer),
      facts.columns,
      facts.parameters,
      facts.relations,
      facts.written_relations,
    ),
    Session(analyzer),
  )
}

fn to_dream_error(problem: AnalysisError) -> Error(AnalysisErrorCause) {
  case problem {
    DatabaseFailed(error) | TreeFailed(QueryFailed(error)) ->
      map_cause(error, DatabaseError)
    TreeFailed(VersionTooOld(text)) ->
      Invalid(error_to_string(problem), ServerTooOld(text))
    TreeFailed(VersionNotTested(text)) ->
      Invalid(error_to_string(problem), ServerTooNew(text))
    TreeFailed(UnknownVersion(text)) ->
      Failed(error_to_string(problem), UnreadableVersion(text))
    ColumnCountMismatch(expected, actual) ->
      Failed(error_to_string(problem), ColumnMismatch(expected, actual))
    HintsRefused(hints) ->
      Invalid(error_to_string(problem), RejectedHints(hints))
    TreeFailed(NoTreeNotice) ->
      Failed(error_to_string(problem), MissingQueryNotice)
    TreeFailed(UnreadableLines) ->
      Failed(error_to_string(problem), MalformedQueryNotice)
    TreeFailed(UnreadableTree(UnexpectedEnd)) ->
      Failed(error_to_string(problem), IncompleteQueryNotice)
    TreeFailed(UnreadableTree(UnexpectedToken(token))) ->
      Failed(error_to_string(problem), UnexpectedQueryToken(token))
    TreeFailed(UnreadableTree(NotAnInteger(token))) ->
      Failed(error_to_string(problem), InvalidQueryInteger(token))
    TreeFailed(WrongQueryCount(total, returning)) ->
      Failed(error_to_string(problem), QueryCountMismatch(total, returning))
  }
}
