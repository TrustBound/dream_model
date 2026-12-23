//// Reads the node text back from the lines of a LOG notice.
////
//// With `debug_pretty_print=on`, `elog_node_display` sends the node text
//// through `pretty_format_node_dump` (src/backend/nodes/print.c, lines 151
//// to 245 in PostgreSQL 16, 17, 18 and 19; the function is the same in all
//// four). It copies the text one byte at a time into lines of at most 78
//// bytes, and ends each line with a newline:
////
//// - a `{` starts a new line, one indent level deeper (line 210);
//// - a `:` starts a new line (line 224);
//// - a `}` goes alone on a new line, one indent level less, and the
////   spaces after it are dropped (line 176);
//// - a `)` that no `)` follows ends the line, and the spaces after it are
////   dropped (line 199);
//// - a line of 78 bytes ends where it is full, and drops nothing.
////
//// An indent level is 3 spaces, and an indent is at most 60 spaces. The
//// formatter does not know escapes, so it counts `\{` and `\}` too.
////
//// So the lines are the node text, with newlines and indents added, and
//// without the spaces after `)` and `}`. `read` takes the newlines and
//// indents out, and then puts the spaces back. Each step reads the text
//// once, and each has one result.

import gleam/bit_array.{byte_size, slice}
import gleam/int.{is_odd, min}
import gleam/list.{drop, reverse}
import gleam/option.{type Option, None, Some}
import gleam/result.{try}

/// The width of a line of `pretty_format_node_dump`.
pub const line_length = 78

/// The spaces of one indent level.
pub const indent_step = 3

/// The widest indent.
pub const widest_indent = 60

const space = 32

const tab = 9

const newline = 10

const backslash = 92

const colon = 58

const open_parenthesis = 40

const close_parenthesis = 41

const open_brace = 123

const close_brace = 125

// --- Step 1: take the newlines and the indents out --------------------------

/// The node text so far: its bytes, the formatter's indent level after
/// them, and the number of backslashes at their end.
type Joined {
  Joined(text: BitArray, level: Int, backslashes: Int)
}

// --- Step 2: put the spaces back ---------------------------------------------

/// A token of node text, with the place after it.
type Token {
  Opening(end: Int, frame: Frame)
  Closing(end: Int)
  Word(end: Int, start: Int)
}

/// A list, or a node. In a node, `joint` is the place of an open space:
/// the end of a name that ends in `)` or `}` and runs on into a field
/// label, such as `a\):colnames`. `labels` counts the field labels after
/// it.
type Frame {
  ListFrame
  NodeFrame(joint: Option(Int), labels: Int)
}

/// The lists and nodes that are open, the places of the spaces to put
/// back (the last one first), and the end of the last token when it is a
/// `)` or a `}`.
type Spacing {
  Spacing(frames: List(Frame), spaces: List(Int), closed_at: Option(Int))
}

/// Returns the node text that PostgreSQL formatted into `output`, byte for
/// byte, or `Error(Nil)` when no node text gives these lines.
pub fn read(output: BitArray) -> Result(BitArray, Nil) {
  output |> join_lines |> try(restore_spaces)
}

/// Removes the newlines and the indents that the formatter added. The
/// result is the node text without the spaces after `)` and `}`.
fn join_lines(output: BitArray) -> Result(BitArray, Nil) {
  start_line(output, Joined(text: <<>>, level: 0, backslashes: 0))
}

/// Removes the indent of the line that starts `rest`. A line that starts
/// with `{` shows the indent of its new level, so all its spaces go.
fn start_line(rest: BitArray, joined: Joined) -> Result(BitArray, Nil) {
  let spaces = get_leading_spaces(rest, 0)
  let indent = case slice(rest, spaces, 1) {
    Ok(<<byte>>) if byte == open_brace -> spaces
    Ok(_) | Error(Nil) -> min(joined.level * indent_step, widest_indent)
  }
  parse_indent(rest, spaces, indent, joined)
}

/// Copies the bytes of a line, up to the newline that ends it. `column` is
/// the place of the first byte of `rest` in the line.
fn parse_line(
  rest: BitArray,
  column: Int,
  joined: Joined,
) -> Result(BitArray, Nil) {
  case rest {
    <<byte, next:bytes>> if byte == newline ->
      parse_newline(next, column, joined)
    <<byte, next:bytes>> -> parse_line(next, column + 1, keep(joined, byte))
    _ -> Error(Nil)
  }
}

/// A newline is the formatter's, except after a backslash that escapes
/// it, in a line that is not full, and before a line that does not start
/// with a brace: then it is a byte of a name. The formatter puts its own
/// newline before each brace.
fn parse_newline(
  next: BitArray,
  column: Int,
  joined: Joined,
) -> Result(BitArray, Nil) {
  let escaped = is_escaped_newline(column, joined, next)
  case escaped {
    True -> parse_line(next, column + 1, keep(joined, newline))
    False -> start_line(next, joined)
  }
}

/// Adds a byte to the text, with the indent level that the formatter
/// counts and the run of backslashes at the end.
fn keep(joined: Joined, byte: Int) -> Joined {
  Joined(
    text: <<joined.text:bits, byte>>,
    level: get_level_after(joined.level, byte),
    backslashes: get_backslashes_after(joined.backslashes, byte),
  )
}

fn get_level_after(level: Int, byte: Int) -> Int {
  case byte {
    _ if byte == open_brace -> level + 1
    _ if byte == close_brace && level > 0 -> level - 1
    _ -> level
  }
}

fn get_backslashes_after(count: Int, byte: Int) -> Int {
  case byte == backslash {
    True -> count + 1
    False -> 0
  }
}

fn get_leading_spaces(bytes: BitArray, count: Int) -> Int {
  case slice(bytes, count, 1) {
    Ok(<<byte>>) if byte == space -> get_leading_spaces(bytes, count + 1)
    Ok(_) | Error(Nil) -> count
  }
}

fn has_opening_brace(bytes: BitArray) -> Bool {
  case slice(bytes, get_leading_spaces(bytes, 0), 1) {
    Ok(<<byte>>) -> byte == open_brace || byte == close_brace
    Ok(_) | Error(Nil) -> False
  }
}

/// Puts back the spaces that the formatter dropped after `)` and `}`.
///
/// After a real `)` or `}`, the node writer writes a space unless a `)` or
/// a `}` follows. After an escaped one, a space can only end a name that
/// is the value of a field, before the next field label. Each field has
/// one value, so the labels from there to the next token that is not a
/// label are field, value, field, ..., field: an odd count before a value
/// and an even count before a `}`. Only one of "space" and "no space"
/// gives that count.
///
/// Each space is decided before the next token that is not a label, so
/// the places come in order.
fn restore_spaces(text: BitArray) -> Result(BitArray, Nil) {
  use spacing <- try(parse_tokens(text, 0, Spacing([], [], None)))
  Ok(add_spaces(text, reverse(spacing.spaces), 0, <<>>))
}

fn parse_tokens(
  text: BitArray,
  position: Int,
  spacing: Spacing,
) -> Result(Spacing, Nil) {
  case get_next_token(text, position) {
    Error(Nil) -> Ok(spacing)
    Ok(token) -> {
      use next <- try(parse_token(text, token, spacing))
      parse_tokens(text, token.end, next)
    }
  }
}

fn parse_token(
  text: BitArray,
  token: Token,
  spacing: Spacing,
) -> Result(Spacing, Nil) {
  let after_close = restore_after_close(spacing, token)
  parse_frame(token, after_close, text)
}

/// The space after a `)` or a `}`, unless a `)` or a `}` follows.
fn restore_after_close(spacing: Spacing, token: Token) -> Spacing {
  case spacing.closed_at, token {
    Some(end), Opening(..) | Some(end), Word(..) ->
      Spacing(..spacing, spaces: [end, ..spacing.spaces], closed_at: None)
    _, _ -> Spacing(..spacing, closed_at: None)
  }
}

fn start_frame(spacing: Spacing, frame: Frame) -> Spacing {
  let settled = settle(spacing, False)
  Spacing(..settled, frames: [frame, ..settled.frames])
}

fn stop_frame(spacing: Spacing, end: Int) -> Result(Spacing, Nil) {
  case spacing.frames {
    [] -> Error(Nil)
    [_, ..] -> {
      let settled = settle(spacing, True)
      Ok(
        Spacing(
          ..settled,
          frames: drop(settled.frames, 1),
          closed_at: Some(end),
        ),
      )
    }
  }
}

/// A word in a node: a field label after an open space is counted; any
/// other word settles the open space, and can open one of its own.
fn parse_word(spacing: Spacing, word: BitArray, start: Int) -> Spacing {
  case spacing.frames, is_label(word) {
    [NodeFrame(joint: Some(joint), labels:), ..outer], True ->
      Spacing(..spacing, frames: [
        NodeFrame(joint: Some(joint), labels: labels + 1),
        ..outer
      ])
    [NodeFrame(..), ..], False ->
      start_joint(settle(spacing, False), word, start)
    _, _ -> spacing
  }
}

fn start_joint(spacing: Spacing, word: BitArray, start: Int) -> Spacing {
  case spacing.frames, get_joint_length(word) {
    [NodeFrame(..), ..outer], Ok(length) ->
      Spacing(..spacing, frames: [
        NodeFrame(joint: Some(start + length), labels: 0),
        ..outer
      ])
    _, _ -> spacing
  }
}

/// Decides the open space of the innermost node at the first token after
/// it that is not a label: a value when `closing` is False, the `}` of
/// the node when it is True.
fn settle(spacing: Spacing, closing: Bool) -> Spacing {
  case spacing.frames {
    [NodeFrame(joint: Some(joint), labels:), ..outer] ->
      Spacing(
        ..spacing,
        frames: [NodeFrame(joint: None, labels: 0), ..outer],
        spaces: add_space(spacing.spaces, joint, is_odd(labels) == closing),
      )
    _ -> spacing
  }
}

fn add_space(spaces: List(Int), place: Int, wanted: Bool) -> List(Int) {
  case wanted {
    True -> [place, ..spaces]
    False -> spaces
  }
}

/// The token from `position` on, or `Error(Nil)` at the end of the text.
fn get_next_token(text: BitArray, position: Int) -> Result(Token, Nil) {
  case slice(text, position, 1) {
    Ok(<<byte>>) if byte == space || byte == newline || byte == tab ->
      get_next_token(text, position + 1)
    Ok(<<byte>>) if byte == open_parenthesis ->
      Ok(Opening(end: position + 1, frame: ListFrame))
    Ok(<<byte>>) if byte == open_brace ->
      Ok(Opening(end: position + 1, frame: NodeFrame(joint: None, labels: 0)))
    Ok(<<byte>>) if byte == close_parenthesis || byte == close_brace ->
      Ok(Closing(end: position + 1))
    Ok(_) -> Ok(Word(end: get_word_end(text, position), start: position))
    Error(Nil) -> Error(Nil)
  }
}

/// The end of the word at `position`. A backslash makes the next byte part
/// of the word.
fn get_word_end(text: BitArray, position: Int) -> Int {
  case slice(text, position, 1) {
    Ok(<<byte>>) if byte == backslash ->
      get_word_end(text, min(position + 2, byte_size(text)))
    Ok(<<byte>>) if byte == space || byte == newline || byte == tab -> position
    Ok(<<byte>>) if byte == open_parenthesis || byte == close_parenthesis ->
      position
    Ok(<<byte>>) if byte == open_brace || byte == close_brace -> position
    Ok(_) -> get_word_end(text, position + 1)
    Error(Nil) -> position
  }
}

/// True for a field label: `:`, a letter or `_`, and then letters, digits
/// and `_`.
fn is_label(word: BitArray) -> Bool {
  case word {
    <<byte, first, rest:bytes>> if byte == colon ->
      is_label_start(first) && has_only_label_bytes(rest)
    _ -> False
  }
}

/// The length of the name in a word that is a name ending in `)` or `}`
/// and then a field label, such as 3 for `a\):colnames`.
fn get_joint_length(word: BitArray) -> Result(Int, Nil) {
  let label_start = get_label_tail_start(word, byte_size(word))
  let joined = has_joint_suffix(word, label_start)
  case joined {
    True -> Ok(label_start - 1)
    False -> Error(Nil)
  }
}

/// The place of the first byte of the run of label bytes that ends at
/// `end`.
fn get_label_tail_start(word: BitArray, end: Int) -> Int {
  case has_label_suffix(slice(word, end - 1, 1)) {
    True -> get_label_tail_start(word, end - 1)
    False -> end
  }
}

fn has_label_suffix(found: Result(BitArray, Nil)) -> Bool {
  case found {
    Ok(<<byte>>) -> is_label_byte(byte)
    _ -> False
  }
}

fn is_closer_and_colon(found: Result(BitArray, Nil)) -> Bool {
  case found {
    Ok(<<closer, separator>>) ->
      { closer == close_parenthesis || closer == close_brace }
      && separator == colon
    _ -> False
  }
}

fn has_label_start(found: Result(BitArray, Nil)) -> Bool {
  case found {
    Ok(<<byte>>) -> is_label_start(byte)
    _ -> False
  }
}

fn has_only_label_bytes(bytes: BitArray) -> Bool {
  case bytes {
    <<byte, rest:bytes>> -> is_label_byte(byte) && has_only_label_bytes(rest)
    _ -> True
  }
}

fn is_label_start(byte: Int) -> Bool {
  is_ascii_letter(byte) || byte == 95
}

fn is_label_byte(byte: Int) -> Bool {
  is_word_byte(byte)
}

/// Copies `text` with a space at each place, in order.
fn add_spaces(
  text: BitArray,
  places: List(Int),
  copied: Int,
  output: BitArray,
) -> BitArray {
  case places {
    [] -> <<output:bits, after(text, copied):bits>>
    [place, ..rest] ->
      add_spaces(text, rest, place, <<
        output:bits,
        part(text, copied, place - copied):bits,
        space,
      >>)
  }
}

/// The `count` bytes from `start`. Each caller checks the size first.
@external(erlang, "binary", "part")
fn part(bytes: BitArray, start: Int, count: Int) -> BitArray

fn after(bytes: BitArray, start: Int) -> BitArray {
  part(bytes, start, byte_size(bytes) - start)
}

fn parse_indent(
  rest: BitArray,
  spaces: Int,
  indent: Int,
  joined: Joined,
) -> Result(BitArray, Nil) {
  case rest, spaces >= indent {
    <<>>, _ -> Ok(joined.text)
    _, True -> parse_line(after(rest, indent), indent, joined)
    _, False -> Error(Nil)
  }
}

fn is_continued_line(column: Int, joined: Joined) -> Bool {
  column < line_length && is_odd(joined.backslashes)
}

fn parse_frame(
  token: Token,
  after_close: Spacing,
  text: BitArray,
) -> Result(Spacing, Nil) {
  case token {
    Opening(frame:, ..) -> Ok(start_frame(after_close, frame))
    Closing(end:) -> stop_frame(after_close, end)
    Word(start:, end:) ->
      Ok(parse_word(after_close, part(text, start, end - start), start))
  }
}

fn has_joint_suffix(word: BitArray, label_start: Int) -> Bool {
  is_closer_and_colon(slice(word, label_start - 2, 2))
  && has_label_start(slice(word, label_start, 1))
}

fn is_word_byte(byte: Int) -> Bool {
  is_label_character(byte)
}

fn is_escaped_newline(column: Int, joined: Joined, next: BitArray) -> Bool {
  is_continued_line(column, joined) && !has_opening_brace(next)
}

fn is_ascii_letter(byte: Int) -> Bool {
  is_uppercase_byte(byte) || is_lowercase_byte(byte)
}

fn is_label_character(byte: Int) -> Bool {
  is_label_start(byte) || is_decimal_byte(byte)
}

fn is_uppercase_byte(byte: Int) -> Bool {
  byte >= 65 && byte <= 90
}

fn is_lowercase_byte(byte: Int) -> Bool {
  byte >= 97 && byte <= 122
}

fn is_decimal_byte(byte: Int) -> Bool {
  byte >= 48 && byte <= 57
}
