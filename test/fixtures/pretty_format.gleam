//// PostgreSQL's `pretty_format_node_dump` (src/backend/nodes/print.c,
//// lines 151 to 245 in PostgreSQL 16, 17, 18 and 19), for the tests of
//// `dream_model/internal/postgres/node_dump`: it breaks node text into the lines
//// that a LOG notice holds with `debug_pretty_print=on`.

import gleam/bit_array.{byte_size}
import gleam/int.{max, min}
import gleam/string.{repeat}

// Independent PostgreSQL pretty-printer limits from print.c. The fixture
// must not take its expected layout from the decoder being checked.
const line_length = 78

const indent_step = 3

const widest_indent = 60

/// The lines so far, the line that is not ended yet (with its indent), and
/// the indent level.
type Lines {
  Lines(output: BitArray, line: BitArray, level: Int)
}

/// Breaks `dump` into lines as `pretty_format_node_dump` does.
pub fn pretty_format(dump: BitArray) -> BitArray {
  format_bytes(dump, Lines(output: <<>>, line: <<>>, level: 0))
}

fn format_bytes(rest: BitArray, lines: Lines) -> BitArray {
  case rest {
    <<byte, next:bytes>> -> {
      let #(placed, after) = place(end_full_line(lines), byte, next)
      format_bytes(after, placed)
    }
    _ -> finish(lines)
  }
}

/// Lines 172 and 237: a line of 78 bytes ends before the next byte.
fn end_full_line(lines: Lines) -> Lines {
  let ended = case byte_size(lines.line) >= line_length {
    True -> Lines(..lines, output: emit(lines.output, lines.line), line: <<>>)
    False -> lines
  }
  indent_empty_line(ended)
}

/// Lines 167 and 168: a new line starts with the indent.
fn indent_empty_line(lines: Lines) -> Lines {
  case lines.line {
    <<>> -> Lines(..lines, line: indent(lines.level))
    _ -> lines
  }
}

fn place(lines: Lines, byte: Int, next: BitArray) -> #(Lines, BitArray) {
  case byte {
    125 -> #(close_brace(lines), drop_spaces(next))
    41 -> close_parenthesis(lines, next)
    123 -> #(open_brace(lines), next)
    58 -> #(
      Lines(..end_line(lines), line: <<indent(lines.level):bits, 58>>),
      next,
    )
    _ -> #(Lines(..lines, line: <<lines.line:bits, byte>>), next)
  }
}

/// Line 176: the data before a `}` ends its line, the `}` goes alone on
/// a line, and the indent level goes down.
fn close_brace(lines: Lines) -> Lines {
  let ended = end_line(lines)
  let level = max(lines.level - 1, 0)
  Lines(
    output: emit(ended.output, <<indent(lines.level):bits, 125>>),
    line: indent(level),
    level:,
  )
}

/// Line 199: a `)` that no `)` follows ends the line.
fn close_parenthesis(lines: Lines, next: BitArray) -> #(Lines, BitArray) {
  let line = <<lines.line:bits, 41>>
  case next {
    <<41, _:bytes>> -> #(Lines(..lines, line:), next)
    _ -> #(
      Lines(
        ..lines,
        output: emit(lines.output, line),
        line: indent(lines.level),
      ),
      drop_spaces(next),
    )
  }
}

/// Line 210: the data before a `{` ends its line, and the `{` starts a
/// line one indent level deeper.
fn open_brace(lines: Lines) -> Lines {
  let ended = end_line(lines)
  let level = lines.level + 1
  Lines(..ended, line: <<indent(level):bits, 123>>, level:)
}

/// Ends the line when it holds more than its indent.
fn end_line(lines: Lines) -> Lines {
  case byte_size(lines.line) == byte_size(indent(lines.level)) {
    True -> lines
    False -> Lines(..lines, output: emit(lines.output, lines.line))
  }
}

/// Line 240: the last line, when it is not empty.
fn finish(lines: Lines) -> BitArray {
  case lines.line {
    <<>> -> lines.output
    _ -> emit(lines.output, lines.line)
  }
}

fn emit(output: BitArray, line: BitArray) -> BitArray {
  <<output:bits, line:bits, "\n":utf8>>
}

fn indent(level: Int) -> BitArray {
  <<repeat(" ", min(level * indent_step, widest_indent)):utf8>>
}

fn drop_spaces(bytes: BitArray) -> BitArray {
  case bytes {
    <<32, rest:bytes>> -> drop_spaces(rest)
    _ -> bytes
  }
}
