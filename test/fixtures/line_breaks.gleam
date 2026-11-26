//// Node text as PostgreSQL's node writer writes it, and where
//// PostgreSQL's `format_node_dump` breaks its lines: for the tests of
//// `dream_model/postgres/node_dump` and of the line breaks of real
//// queries.

import dream_model/postgres/node_dump.{line_length}
import gleam/bit_array.{byte_size, slice}
import gleam/list.{filter, flat_map, map, unique}
import gleam/string.{concat}

/// A name as `outToken` writes it: a backslash before a space, a newline,
/// a tab, a parenthesis, a brace and a backslash, and before a first `<`,
/// `"` or digit, or a first `+` or `-` before a digit or a `.`. An empty
/// name is `""`.
pub fn escaped(name: String) -> String {
  let body =
    string.to_graphemes(name)
    |> map(fn(character) {
      case character {
        " " | "\n" | "\t" | "(" | ")" | "{" | "}" | "\\" -> "\\" <> character
        _ -> character
      }
    })
    |> concat
  let first = string.slice(name, 0, 1)
  let second = string.slice(name, 1, 1)
  let leading = case first, is_digit(first), is_digit(second) || second == "." {
    "<", _, _ | "\"", _, _ -> True
    _, True, _ -> True
    "+", _, True | "-", _, True -> True
    _, _, _ -> False
  }
  case name, leading {
    "", _ -> "\"\""
    _, True -> "\\" <> body
    _, False -> body
  }
}

pub fn is_digit(character: String) -> Bool {
  string.contains("0123456789", character) && character != ""
}

/// What a case covers: the column of the first byte of the token in its
/// line (77, 78, or 79 for the first byte after a break), a token of
/// exactly 78 bytes or longer, and the bytes at each break in the token.
pub fn classes(dump: BitArray, start: Int, size: Int) -> List(String) {
  let ends = line_ends(dump, 0, [])
  let column = column_of(ends, start, 0)
  let first = case column {
    77 -> ["starts at column 77"]
    78 -> ["starts at column 78"]
    1 -> ["starts at column 79"]
    _ -> []
  }
  let sized = case size == line_length, size > line_length {
    True, _ -> ["exactly 78 bytes"]
    _, True -> ["longer than 78 bytes"]
    _, _ -> []
  }
  let at_breaks =
    filter(ends, fn(end) { end.0 > start && end.0 < start + size })
    |> flat_map(fn(end) { break_classes(dump, end.0, end.1) })
  unique(flat_map([first, sized, at_breaks], fn(items) { items }))
}

pub fn break_classes(
  dump: BitArray,
  position: Int,
  dropped: Bool,
) -> List(String) {
  let before = byte(dump, position - 1)
  let next = byte(dump, position)
  [
    #(dropped && before == 92, "an escaped space at the break"),
    #(dropped && before != 92, "a space at the break"),
    #(!dropped && before == 92, "a backslash at the break"),
    #(
      !dropped && next >= 128 && next < 192,
      "a UTF-8 character split by the break",
    ),
    #(!dropped, "a break inside the token"),
  ]
  |> filter(fn(entry) { entry.0 })
  |> map(fn(entry) { entry.1 })
}

/// The end of each line in the text, and whether the break dropped a
/// space, by the rules of `format_node_dump`.
pub fn line_ends(
  dump: BitArray,
  start: Int,
  ends: List(#(Int, Bool)),
) -> List(#(Int, Bool)) {
  let rest = byte_size(dump) - start
  case rest <= line_length {
    True -> list.reverse(ends)
    False ->
      case byte(dump, start + line_length) == 32 {
        True ->
          line_ends(dump, start + line_length + 1, [
            #(start + line_length, True),
            ..ends
          ])
        False ->
          case last_space(dump, start, start + line_length - 1) {
            Ok(position) ->
              line_ends(dump, position + 1, [#(position, True), ..ends])
            Error(Nil) ->
              line_ends(dump, start + line_length, [
                #(start + line_length, False),
                ..ends
              ])
          }
      }
  }
}

pub fn last_space(
  dump: BitArray,
  start: Int,
  position: Int,
) -> Result(Int, Nil) {
  case position > start {
    False -> Error(Nil)
    True ->
      case byte(dump, position) == 32 {
        True -> Ok(position)
        False -> last_space(dump, start, position - 1)
      }
  }
}

/// The column, from 1, of the byte at `position`: its distance from the
/// start of its line.
pub fn column_of(
  ends: List(#(Int, Bool)),
  position: Int,
  line_start: Int,
) -> Int {
  case ends {
    [#(end, dropped), ..rest] if end <= position -> {
      let next_start = case dropped {
        True -> end + 1
        False -> end
      }
      column_of(rest, position, next_start)
    }
    _ -> position - line_start + 1
  }
}

pub fn byte(bytes: BitArray, position: Int) -> Int {
  case slice(bytes, position, 1) {
    Ok(<<value>>) -> value
    _ -> -1
  }
}

/// True when the text has one of the two line breaks with two readings:
/// a line, not the last one, of 78 bytes with no space at a position from
/// 1 to 77 (rule 1 or rule 3), or a last line of 78 bytes (rule 1 can have
/// dropped a space at the end of the text).
pub fn has_ambiguous_line(dump: BitArray) -> Bool {
  let ends = line_ends(dump, 0, [])
  let last_start = case list.last(ends) {
    Ok(#(end, True)) -> end + 1
    Ok(#(end, False)) -> end
    Error(Nil) -> 0
  }
  byte_size(dump) - last_start == line_length || ambiguous_from(dump, 0, ends)
}

pub fn ambiguous_from(
  dump: BitArray,
  start: Int,
  ends: List(#(Int, Bool)),
) -> Bool {
  case ends {
    [] -> False
    [#(end, dropped), ..rest] ->
      { end - start == line_length && no_space(dump, start + 1, end) }
      || ambiguous_from(
        dump,
        case dropped {
          True -> end + 1
          False -> end
        },
        rest,
      )
  }
}

pub fn no_space(dump: BitArray, position: Int, end: Int) -> Bool {
  case position >= end {
    True -> True
    False -> byte(dump, position) != 32 && no_space(dump, position + 1, end)
  }
}
