//// Checks that the lines of a query tree notice read back to node text
//// that PostgreSQL's formatter breaks into the same lines.

import dream_errors.{type Error}
import dream_model/postgres/node_dump.{read}
import dream_postgres/config.{type ServerNotice}
import dream_postgres/error.{type PostgresError}
import dream_postgres/server_text.{type Described}
import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import fixtures/pretty_format.{pretty_format}
import gleam/list.{filter_map, last}
import gleam/option.{Some}
import gleam/result.{try}
import gleam/string.{inspect}

/// Passes when Describe gave a query tree notice, and `read` gives node
/// text that `pretty_format` breaks into the exact lines of the notice.
///
/// ```gleam
/// describe(connection, <<"select 1 as \"a)\"":utf8>>)
/// |> should
/// |> be_read_back_exactly
/// |> or_fail_with("Expected the exact lines")
/// ```
pub fn be_read_back_exactly(
  result: MatchResult(Result(Described, Error(PostgresError))),
) -> MatchResult(BitArray) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(described) -> check(described)
  }
}

fn check(
  described: Result(Described, Error(PostgresError)),
) -> MatchResult(BitArray) {
  let lines = result.map_error(described, inspect) |> try(tree_lines)
  let again = try(lines, reformat)
  case lines, again {
    Ok(expected), Ok(found) if expected == found -> MatchOk(found)
    _, _ ->
      MatchFailed(AssertionFailure(
        operator: "be_read_back_exactly",
        message: "",
        payload: Some(CustomMatcherFailure(
          actual: inspect(lines),
          description: "expected lines that read back to the same lines",
        )),
      ))
  }
}

fn tree_lines(described: Described) -> Result(BitArray, String) {
  described.notices
  |> filter_map(tree_detail)
  |> last
  |> result.replace_error("no query tree notice")
}

fn tree_detail(notice: ServerNotice(BitArray)) -> Result(BitArray, Nil) {
  case notice.message, notice.detail {
    <<"rewritten parse tree":utf8, _:bytes>>, Some(detail) -> Ok(detail)
    _, _ -> Error(Nil)
  }
}

fn reformat(lines: BitArray) -> Result(BitArray, String) {
  read(lines)
  |> result.map(pretty_format)
  |> result.replace_error("no reading")
}
