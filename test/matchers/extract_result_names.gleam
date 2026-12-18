//// Gives the result column names of a captured query.

import dream_model/postgres/node.{type Node, get_field, items, text}
import dream_model/postgres/tree.{type Captured, type TreeError}
import dream_test/types.{type MatchResult, MatchFailed, MatchOk}
import gleam/list.{filter, map}
import gleam/result

/// Gives the names of the result columns of the query that `capture`
/// returned, in order, or its error.
///
/// ```gleam
/// capture(connection, "select 1 as \"a)\"")
/// |> should
/// |> extract_result_names
/// |> be_equal(Ok(["a)"]))
/// |> or_fail_with("Expected the name a)")
/// ```
pub fn extract_result_names(
  result: MatchResult(Result(Captured, TreeError)),
) -> MatchResult(Result(List(String), TreeError)) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(captured) -> MatchOk(result.map(captured, result_names))
  }
}

fn result_names(captured: Captured) -> List(String) {
  items(get_field(captured.query, "targetList"))
  |> filter(is_result_column)
  |> map(resname)
}

fn is_result_column(entry: Node) -> Bool {
  text(get_field(entry, "resjunk")) == "false"
}

fn resname(entry: Node) -> String {
  text(get_field(entry, "resname"))
}
