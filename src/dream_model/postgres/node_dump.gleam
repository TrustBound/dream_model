//// The line breaks that PostgreSQL puts into the node text of a LOG
//// notice, and their exact inverse.
////
//// With `debug_pretty_print=off`, `elog_node_display` sends the node text
//// through `format_node_dump` (src/backend/nodes/print.c, line 97 in
//// PostgreSQL 16, 17, 18 and 19; the function is the same in all four).
//// It copies up to 78 bytes into a line, and then:
////
//// 1. when the next byte is a space, it ends the line there and drops
////    that space;
//// 2. else, when the line has a space at a position from 1 to 77, it ends
////    the line at the last such space and drops that space;
//// 3. else, it ends the line after the 78 bytes and drops nothing.
////
//// Each line ends with a newline, also the last one. A line of less than
//// 78 bytes thus ends where a space was dropped. A line of 78 bytes that has
//// a space at a position from 1 to 77 also ends where a space was dropped
//// (rule 1). Only a line of 78 bytes with no space at a position from 1 to
//// 77 has two readings: rule 1 dropped a space, or rule 3 dropped nothing.
////
//// The node text can also hold newline bytes of its own: `outToken`
//// writes a newline of a name as a backslash and the newline. So a newline
//// is a line break only where the rules put one.

import dream_model/postgres/node.{type Writer, feed, finished, writer}
import gleam/bit_array.{byte_size}
import gleam/list.{reverse, unique}
import gleam/result

/// The width of a line of `format_node_dump`.
pub const line_length = 78

const space = 32

const newline = 10

const backslash = 92

/// Breaks the node text into lines exactly as PostgreSQL's
/// `format_node_dump` does.
pub fn format(dump: BitArray) -> BitArray {
  format_lines(dump, [])
}

fn format_lines(rest: BitArray, lines: List(BitArray)) -> BitArray {
  let size = byte_size(rest)
  case size {
    0 -> bit_array.concat(reverse(lines))
    _ if size <= line_length ->
      bit_array.concat(reverse([<<newline>>, rest, ..lines]))
    _ -> {
      let line = part(rest, 0, line_length)
      case byte_at(rest, line_length) == space {
        True ->
          format_lines(after(rest, line_length + 1), [
            <<newline>>,
            line,
            ..lines
          ])
        False ->
          case last_space(line, line_length - 1) {
            Ok(position) ->
              format_lines(after(rest, position + 1), [
                <<newline>>,
                part(line, 0, position),
                ..lines
              ])
            Error(Nil) ->
              format_lines(after(rest, line_length), [
                <<newline>>,
                line,
                ..lines
              ])
          }
      }
    }
  }
}

/// The last space at a position from `position` down to 1.
fn last_space(line: BitArray, position: Int) -> Result(Int, Nil) {
  case position > 0 {
    False -> Error(Nil)
    True ->
      case byte_at(line, position) == space {
        True -> Ok(position)
        False -> last_space(line, position - 1)
      }
  }
}

/// Every node text that PostgreSQL's node writer can write and that
/// `format` turns into `output`, each one time, up to the space between
/// two tokens: where a space and no space give the same tokens (a
/// delimiter on one side, with no backslash to escape it), only the
/// reading with the space is given. The two readings have the same
/// tokens, so they give the same node.
///
/// It reads the output line by line. A newline is a line break only where
/// one of the three rules can put one, and it is a byte of the text only
/// after a backslash. Each line goes to a `node.Writer`, which checks each
/// token that ends in it by the rules of the node writer, so a reading
/// that breaks a rule stops at the line after the break. Each reading is
/// checked with `format` at the end, so a reading is never a text that
/// PostgreSQL would break in another way.
///
/// The time is linear in the length of the output when each line break
/// has one reading that the node writer can write. Two readings that the
/// node writer can both write, such as `"a" "b"` and `"a""b"` in a list,
/// double the readings for each such break.
pub fn readings(output: BitArray) -> List(BitArray) {
  read_with_steps(output).0
}

/// The readings of `output`, and the number of steps of the reader: one
/// step for each byte that it looks at to find the end of a line. The
/// tests check the bound of the reader with it.
pub fn read_with_steps(output: BitArray) -> #(List(BitArray), Int) {
  let #(found, steps) = read_lines(output, space, [], writer())
  let texts =
    found
    |> list.map(fn(pieces) { bit_array.concat(reverse(pieces)) })
    |> unique
    |> list.filter(fn(text) { format(text) == output })
  #(texts, steps)
}

/// The readings and the steps of two ways to read on.
fn both(
  first: #(List(List(BitArray)), Int),
  second: #(List(List(BitArray)), Int),
) -> #(List(List(BitArray)), Int) {
  #(append_lists(first.0, second.0), first.1 + second.1)
}

/// The pieces of each reading, in reverse order, and the steps. `previous`
/// is the last byte of the text before this line, and `writer` has checked
/// the text before this line by the rules of PostgreSQL's node writer.
fn read_lines(
  rest: BitArray,
  previous: Int,
  pieces: List(BitArray),
  writer: Writer,
) -> #(List(List(BitArray)), Int) {
  read_line(rest, 0, previous, pieces, writer)
}

/// Looks for the end of the line that starts `rest`, from `position` on.
fn read_line(
  rest: BitArray,
  position: Int,
  previous: Int,
  pieces: List(BitArray),
  writer: Writer,
) -> #(List(List(BitArray)), Int) {
  case position > line_length || position >= byte_size(rest) {
    True -> #([], 1)
    False ->
      case byte_at(rest, position) == newline {
        False -> {
          let #(found, steps) =
            read_line(rest, position + 1, previous, pieces, writer)
          #(found, steps + 1)
        }
        True -> {
          let before = case position {
            0 -> previous
            _ -> byte_at(rest, position - 1)
          }
          let as_text = case position < line_length && before == backslash {
            True -> read_line(rest, position + 1, previous, pieces, writer)
            False -> #([], 0)
          }
          let #(found, steps) =
            both(breaks(rest, position, previous, pieces, writer), as_text)
          #(found, steps + 1)
        }
      }
  }
}

/// The readings where the newline at `position` ends the line.
fn breaks(
  rest: BitArray,
  position: Int,
  previous: Int,
  pieces: List(BitArray),
  writer: Writer,
) -> #(List(List(BitArray)), Int) {
  let line = part(rest, 0, position)
  let next = after(rest, position + 1)
  let last = case position {
    0 -> previous
    _ -> byte_at(line, position - 1)
  }
  case position, byte_size(next) {
    0, _ -> #([], 0)
    _, 0 ->
      case feed(writer, line) |> result.map(finished) {
        Ok(True) -> #([[line, ..pieces]], 0)
        _ -> #([], 0)
      }
    _, _ if position < line_length ->
      case no_space(next, 0, line_length - position) {
        True ->
          go_on(next, space, [<<space>>, line, ..pieces], writer, line, True)
        False -> #([], 0)
      }
    _, _ -> {
      let with_space =
        go_on(next, space, [<<space>>, line, ..pieces], writer, line, True)
      let two_readings =
        byte_at(next, 0) != space
        && !same_tokens([line, ..pieces], last, byte_at(next, 0))
      case two_readings {
        False -> with_space
        True ->
          both(
            with_space,
            go_on(next, last, [line, ..pieces], writer, line, False),
          )
      }
    }
  }
}

/// Feeds the line, and the dropped space when there is one, to the writer,
/// and reads the next lines when the node writer can have written them.
fn go_on(
  next: BitArray,
  previous: Int,
  pieces: List(BitArray),
  writer: Writer,
  line: BitArray,
  dropped: Bool,
) -> #(List(List(BitArray)), Int) {
  let bytes = case dropped {
    True -> <<line:bits, space>>
    False -> line
  }
  case feed(writer, bytes) {
    Ok(writer) -> read_lines(next, previous, pieces, writer)
    Error(Nil) -> #([], 0)
  }
}

/// True when a space between the last byte of the text so far and `next`
/// gives the same tokens as no space: one of the two is a delimiter, and
/// no backslash escapes it. Then the reading with the dropped space stands
/// for both.
fn same_tokens(pieces: List(BitArray), last: Int, next: Int) -> Bool {
  // The line of 78 bytes is the first piece: count the backslashes before
  // its last byte, and with that byte when it is a backslash.
  let end = case last == backslash {
    True -> line_length
    False -> line_length - 1
  }
  let run = trailing_backslashes(pieces, end, 0)
  let last_is_delimiter = is_delimiter(last) && run % 2 == 0
  let escapes_next = last == backslash && run % 2 == 1
  last_is_delimiter || { is_delimiter(next) && !escapes_next }
}

/// The number of backslashes at the end of the text so far. For a last
/// byte that is not a backslash, the run before it.
/// The number of backslashes before byte `end` of the last piece, also
/// in the pieces before it when the run reaches the start of a piece.
fn trailing_backslashes(pieces: List(BitArray), end: Int, count: Int) -> Int {
  case pieces {
    [] -> count
    [piece, ..before] ->
      case end > 0 && byte_at(piece, end - 1) == backslash {
        True -> trailing_backslashes(pieces, end - 1, count + 1)
        False ->
          case end == 0 {
            True ->
              trailing_backslashes(before, byte_size_of_first(before), count)
            False -> count
          }
      }
  }
}

fn byte_size_of_first(pieces: List(BitArray)) -> Int {
  case pieces {
    [piece, ..] -> byte_size(piece)
    [] -> 0
  }
}

fn is_delimiter(byte: Int) -> Bool {
  byte == 40 || byte == 41 || byte == 123 || byte == 125
}

/// True when the `count` bytes of `bytes` from `start` exist and none of
/// them is a space.
fn no_space(bytes: BitArray, start: Int, count: Int) -> Bool {
  case byte_size(bytes) >= start + count {
    False -> False
    True -> no_space_from(bytes, start, start + count)
  }
}

fn no_space_from(bytes: BitArray, position: Int, end: Int) -> Bool {
  case position >= end {
    True -> True
    False ->
      byte_at(bytes, position) != space
      && no_space_from(bytes, position + 1, end)
  }
}

fn append_lists(first: List(a), second: List(a)) -> List(a) {
  case second {
    [] -> first
    _ -> list.append(first, second)
  }
}

/// The byte at `position`. Each caller checks the size first.
@external(erlang, "binary", "at")
fn byte_at(bytes: BitArray, position: Int) -> Int

/// The `count` bytes from `start`. Each caller checks the size first.
@external(erlang, "binary", "part")
fn part(bytes: BitArray, start: Int, count: Int) -> BitArray

fn after(bytes: BitArray, start: Int) -> BitArray {
  part(bytes, start, byte_size(bytes) - start)
}
