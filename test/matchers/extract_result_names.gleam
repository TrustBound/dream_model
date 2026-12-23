//// Gives result names in the order returned by PostgreSQL.

import dream_errors.{type Error}
import dream_model/explanation.{type Analysis, type AnalysisErrorCause}
import dream_test/types.{type MatchResult, MatchFailed, MatchOk}
import gleam/list.{map}
import gleam/result

/// Match the result names of a SQL explanation.
pub fn extract_result_names(
  result: MatchResult(Result(Analysis, Error(AnalysisErrorCause))),
) -> MatchResult(Result(List(String), Error(AnalysisErrorCause))) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(captured) -> MatchOk(result.map(captured, result_names))
  }
}

fn result_names(analysis: Analysis) -> List(String) {
  map(analysis.columns, fn(column) { column.name })
}
