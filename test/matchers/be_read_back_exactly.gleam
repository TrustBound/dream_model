//// Checks that the lines of a query tree notice read back to node text
//// that PostgreSQL's formatter breaks into the same lines.

import dream_model/postgres/node_dump.{read}
import dream_model/postgres/wire.{type Description, type Notice, type WireError}
import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import fixtures/pretty_format.{pretty_format}
import gleam/list.{filter_map, key_find, last}
import gleam/option.{Some}
import gleam/result.{try}
import gleam/string.{inspect}

/// Passes when Describe gave a query tree notice, and `read` gives node
/// text that `pretty_format` breaks into the exact lines of the notice.
///
/// ```gleam
/// describe(connection, "select 1 as \"a)\"")
/// |> should
/// |> be_read_back_exactly
/// |> or_fail_with("Expected the exact lines")
/// ```
pub fn be_read_back_exactly(
  result: MatchResult(Result(Description, WireError)),
) -> MatchResult(BitArray) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(described) -> check(described)
  }
}

fn check(described: Result(Description, WireError)) -> MatchResult(BitArray) {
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

fn tree_lines(description: Description) -> Result(BitArray, String) {
  description.notices
  |> filter_map(tree_detail)
  |> last
  |> result.replace_error("no query tree notice")
}

fn tree_detail(notice: Notice) -> Result(BitArray, Nil) {
  case key_find(notice.fields, "M") {
    Ok(<<"rewritten parse tree":utf8, _:bytes>>) -> key_find(notice.fields, "D")
    _ -> Error(Nil)
  }
}

fn reformat(lines: BitArray) -> Result(BitArray, String) {
  read(lines)
  |> result.map(pretty_format)
  |> result.replace_error("no reading")
}
