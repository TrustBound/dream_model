//// Reformat the actual encoding request with the independent PostgreSQL
//// formatter and compare it with the notice on the server.

import dream_test/types.{
  type MatchResult, AssertionFailure, CustomMatcherFailure, MatchFailed, MatchOk,
}
import fixtures/pretty_format.{pretty_format}
import gleam/option.{Some}
import gleam/string.{inspect}

pub fn be_read_back_exactly(
  result: MatchResult(#(BitArray, BitArray)),
) -> MatchResult(BitArray) {
  case result {
    MatchFailed(failure) -> MatchFailed(failure)
    MatchOk(#(expected, bytes)) -> check(expected, bytes)
  }
}

fn check(expected, bytes) {
  let found = pretty_format(bytes)
  case found == expected, expected {
    True, <<_, _:bits>> -> MatchOk(found)
    _, _ ->
      MatchFailed(AssertionFailure(
        operator: "be_read_back_exactly",
        message: "",
        payload: Some(CustomMatcherFailure(
          actual: inspect(found),
          description: "expected the original nonempty PostgreSQL notice",
        )),
      ))
  }
}
