//// Tests for `dream_model/postgres/node_dump`: the line breaks of
//// PostgreSQL's `format_node_dump` and their inverse, for each kind of
//// token that PostgreSQL's node writer can put into the text.
////
//// `format_node_dump` is at src/backend/nodes/print.c:97 in PostgreSQL 16,
//// 17, 18 and 19, the same function in each. The node writer is
//// src/backend/nodes/outfuncs.c. Its lines in 16 / 17 / 18 / 19:
////
//// | Kind | Writer | Lines | Length |
//// |---|---|---|---|
//// | `{` and `}` around a node | `outNode` | 834 / 716 / 730 / 727 | 1 |
//// | node name, `{QUERY` | `WRITE_NODE_TYPE` | 40 / 43 / 43 / 43 | fixed, at most 30 |
//// | field label, `:resname` | each `WRITE_*_FIELD` | 44 / 47 / 47 / 47 on | fixed, at most 30 |
//// | integer, enum, oid, location | `WRITE_INT_FIELD` and the rest | 44-91 / 47-94 / 47-100 / 47-100 | at most 20 |
//// | `true`, `false` | `WRITE_BOOL_FIELD`, `_outBoolean` | 80, 661 / 83, 664 / 89, 678 / 89, 675 | 4 or 5 |
//// | one character | `outChar` | 187 / 190 / 196 / 196 | 1 to 2, or `<>` |
//// | float field | `outDouble` | 208 / 211 / 217 / 217 | at most 24 |
//// | name or string field, escaped | `outToken` | 146 / 149 / 155 / 155 | any |
//// | `<>` (NULL) and `""` (empty string) | `outToken`, `outNode` | 146 / 149 / 155 / 155 | 2 |
//// | string node, `"..."` | `_outString` | 667 / 670 / 684 / 681 | any |
//// | numeric literal node, raw | `_outFloat` | 651 / 654 / 668 / 665 | any |
//// | bit string node, `b0101` | `_outBitString` | 681 / 684 / 698 / 695 | any |
//// | integer node | `_outInteger` | 645 / 648 / 662 / 659 | at most 11 |
//// | list, `(` and `)`, `(i`, `(o`, `(x` | `_outList` | 272 / 275 / 281 / 281 | 1 or 2 |
//// | bitmapset, `(b` | `outBitmapset` | 322 / 325 / 331 / 331 | 2 |
//// | scalar array, `( 1 2)` | `WRITE_SCALAR_ARRAY` | 224 / 227 / 233 / 233 | 1 |
//// | node array | `writeNodeArray` | 252 / 255 / 261 / 261 | 1 |
//// | datum, `4 [ 1 0 0 0 ]` | `outDatum`, `_outConst` | 338, 379 / 341, 382 / 347, 388 / 347, 387 | numbers, `[` and `]` |
//// | `:boolop and` | `_outBoolExpr` | 399 / 402 / 408 / 407 | 2 or 3 |
//// | expression kind, ` IN` | `_outA_Expr` | 573 / 576 / 588 / 585 | fixed |
////
//// Only three kinds can be longer than a line: an `outToken` name or
//// string, a `_outString` string, and a raw numeric literal or bit string.
//// Delimiters with no space between them (`})})`) can also make a run of
//// any length. Every other kind is at most 30 bytes, so it can start at
//// any column but never fills a line: the tests put it at each column.
////
//// Each test writes the text as the node writer does, breaks it with
//// `format`, a port of `format_node_dump`, and reads it back with
//// `readings`. The property test does this for 100,000 random texts.

import dream_model/postgres/node.{tokens, valid_prefix}
import dream_model/postgres/node_dump.{format, readings}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/line_breaks.{classes, escaped, has_ambiguous_line}
import fuzz/random.{type Random, between, choose, numbers}
import gleam/bit_array.{byte_size, from_string}
import gleam/int.{to_string}
import gleam/io.{println}
import gleam/list.{contains, filter, flat_map, fold, length, map, repeat, unique}
import gleam/string.{concat, join}

pub fn tests() -> TestSuite {
  describe("dream_model/postgres/node_dump", [
    format_tests(),
    kind_tests(),
    reading_tests(),
    time_tests(),
    property_tests(),
  ])
}

// --- format ----------------------------------------------------------------

fn format_case(name: String, dump: String, expected: String) {
  it("format " <> name, fn() {
    // Act
    let output = format(from_string(dump))

    // Assert
    output
    |> should
    |> be_equal(from_string(expected))
    |> or_fail_with("Expected the lines of format_node_dump")
  })
}

fn format_tests() {
  let a77 = string.repeat("a", 77)
  let a78 = string.repeat("a", 78)
  group("format", [
    format_case("writes nothing for an empty text", "", ""),
    format_case("ends a short text with a newline", "{A :b 1}", "{A :b 1}\n"),
    format_case("ends a text of 78 bytes with one newline", a78, a78 <> "\n"),
    format_case("drops the space after 78 bytes", a78 <> " b", a78 <> "\nb\n"),
    format_case(
      "breaks at the last space at a position from 1 to 77",
      "x " <> a77 <> "b",
      "x\n" <> a77 <> "b\n",
    ),
    format_case(
      "does not break at a space at position 0",
      " " <> a78 <> "b",
      " " <> a77 <> "\nab\n",
    ),
    format_case(
      "breaks after 78 bytes when the line has no space",
      a78 <> "b",
      a78 <> "\nb\n",
    ),
  ])
}

// --- Each kind of token ----------------------------------------------------

/// A kind of token, and tokens of that kind as the node writer writes
/// them.
type Kind {
  Kind(name: String, tokens: List(String), long: Bool, label: String)
}

fn kinds() -> List(Kind) {
  let long_names = [
    string.repeat("n", 63),
    string.repeat("(", 63),
    string.repeat("a b", 21),
    string.repeat("\\", 63),
    string.repeat("é", 31),
    string.repeat("x\ty\n", 15),
    string.repeat("(", 39),
    string.repeat("(", 40),
    string.repeat("é(", 21),
  ]
  [
    Kind("braces", ["{A}", nested(40), nested(80)], True, "b"),
    Kind(
      "node name",
      ["{QUERY}", "{RANGETBLENTRY}", "{JSONTABLEPATHSCAN}"],
      False,
      "b",
    ),
    Kind(
      "field label",
      [":resname", ":constvalue", ":hasTargetSRFs", ":stmt_location"],
      False,
      "b",
    ),
    Kind(
      "integer",
      ["0", "-1", "-2147483648", "4294967295", "18446744073709551615"],
      False,
      "b",
    ),
    Kind("boolean", ["true", "false"], False, "b"),
    Kind("character", ["r", "\\(", "\\ ", "<>"], False, "b"),
    Kind("float", ["1.7976931348623157e+308", "-0", "5e-324"], False, "b"),
    Kind("null and empty string", ["<>", "\"\""], False, "b"),
    Kind("name", map(long_names, escaped), True, "b"),
    Kind(
      "string node",
      map(long_names, fn(name) { "\"" <> escaped(name) <> "\"" }),
      True,
      "b",
    ),
    Kind(
      "numeric literal",
      ["1." <> string.repeat("0", 120), string.repeat("9", 78)],
      True,
      "b",
    ),
    Kind("bit string", ["b" <> string.repeat("01", 60)], True, "b"),
    Kind(
      "list",
      ["(i 1 2)", "(o 3)", "(x 4)", "(b 5 6)", "( 1 2)", "(\"a\" \"b\")", "<>"],
      False,
      "b",
    ),
    Kind(
      "datum",
      ["4 [ 1 0 0 0 ]", "0 [ ]", "8 [ -1 -1 -1 -1 -1 -1 -1 -1 ]"],
      False,
      "constvalue",
    ),
    Kind("boolean operator", ["and", "or", "not"], False, "boolop"),
  ]
}

/// Nodes in nodes, `depth` deep: `{A :b {A :b {A}}}`, which ends with a run
/// of `depth + 1` closing braces.
fn nested(depth: Int) -> String {
  string.repeat("{A :b ", depth) <> "{A}" <> string.repeat("}", depth)
}

/// The text of a node with the token as the value of `label`: after a
/// field with a word of `pad` bytes, or in `pad` lists, as in `(("name"))`,
/// so that the token can start at any column. The text is node text that
/// PostgreSQL's node writer can write.
fn place(
  pad: Int,
  token: String,
  glued: Bool,
  label: String,
) -> #(String, Int) {
  let prefix = case glued {
    False -> "{QUERY :a p" <> string.repeat("p", pad) <> " :" <> label <> " "
    True -> "{QUERY :" <> label <> " " <> string.repeat("(", pad)
  }
  let suffix = case glued {
    False -> " :c 1}"
    True -> string.repeat(")", pad) <> " :c 1}"
  }
  #(prefix <> token <> suffix, byte_size(from_string(prefix)))
}

/// Every case of a kind: each token after each pad from 0 to 80 bytes,
/// in both placements.
/// Gives the cases whose text is not among its readings, the readings of
/// more than one text that has no ambiguous line, and the classes that
/// the cases cover.
fn run_kind(kind: Kind) -> #(List(String), List(String), List(String)) {
  flat_map(kind.tokens, fn(token) {
    flat_map(numbers(0, 80), fn(pad) {
      [#(pad, token, False), #(pad, token, True)]
    })
  })
  |> fold(#([], [], []), fn(found, case_) {
    let #(wrong, unexplained, covered) = found
    let #(pad, token, glued) = case_
    let #(text, start) = place(pad, token, glued, kind.label)
    let dump = from_string(text)
    let output = format(dump)
    let read = readings(output)
    let name = kind.name <> " " <> to_string(pad) <> " " <> token
    let wrong = case reads_back(read, dump) {
      True -> wrong
      False -> [name, ..wrong]
    }
    let unexplained = case length(read) > 1 && !has_ambiguous_line(dump) {
      True -> [name, ..unexplained]
      False -> unexplained
    }
    #(
      wrong,
      unexplained,
      unique(list.append(
        covered,
        classes(dump, start, byte_size(from_string(token))),
      )),
    )
  })
}

fn kind_case(kind: Kind) {
  let required = [
    "starts at column 77", "starts at column 78", "starts at column 79",
  ]
  it(kind.name <> ": each token at each column reads back", fn() {
    // Act
    let #(wrong, unexplained, covered) = run_kind(kind)

    // Assert
    #(
      wrong,
      unexplained,
      filter(required, fn(class) { !contains(covered, class) }),
    )
    |> should
    |> be_equal(#([], [], []))
    |> or_fail_with("Expected each text among its readings, at each column")
  })
}

fn long_case(
  name: String,
  tokens: List(String),
  label: String,
  required: List(String),
) {
  it(name <> ": the breaks inside a long token read back", fn() {
    // Act
    let #(wrong, unexplained, covered) =
      run_kind(Kind(name, tokens, True, label))

    // Assert
    #(
      wrong,
      unexplained,
      filter(required, fn(class) { !contains(covered, class) }),
    )
    |> should
    |> be_equal(#([], [], []))
    |> or_fail_with("Expected each text among its readings, with each break")
  })
}

fn kind_tests() {
  let long = [
    "exactly 78 bytes", "longer than 78 bytes", "a break inside the token",
  ]
  group(
    "each kind of token",
    list.append(map(kinds(), kind_case), [
      long_case(
        "name",
        [escaped(string.repeat("(", 39)), escaped(string.repeat("(", 63))],
        "b",
        ["exactly 78 bytes", "longer than 78 bytes", "a backslash at the break"],
      ),
      long_case("name with spaces", [escaped(string.repeat("ab ", 21))], "b", [
        "an escaped space at the break",
      ]),
      long_case(
        "datum",
        ["40 [ " <> string.repeat("1 ", 40) <> "]"],
        "constvalue",
        ["a space at the break"],
      ),
      long_case(
        "name with UTF-8 characters",
        [escaped(string.repeat("é(", 21)), escaped(string.repeat("é", 31))],
        "b",
        ["a UTF-8 character split by the break", "longer than 78 bytes"],
      ),
      long_case(
        "string node",
        ["\"" <> escaped(string.repeat("(", 38)) <> "\""],
        "b",
        ["exactly 78 bytes", "a break inside the token"],
      ),
      long_case(
        "numeric literal",
        ["1." <> string.repeat("0", 120), string.repeat("9", 78)],
        "b",
        long,
      ),
      long_case(
        "bit string",
        ["b" <> string.repeat("01", 60), "b" <> string.repeat("1", 77)],
        "b",
        long,
      ),
      long_case("closing braces", [nested(77), nested(120)], "b", [
        "longer than 78 bytes", "a break inside the token",
      ]),
    ]),
  )
}

/// True when a reading has the tokens of the text. A reading can differ
/// from the text only by a space next to a delimiter (see `readings`).
fn reads_back(read: List(BitArray), dump: BitArray) -> Bool {
  let expected = case bit_array.to_string(dump) {
    Ok(text) -> tokens(text)
    Error(Nil) -> []
  }
  list.any(read, fn(reading) {
    case bit_array.to_string(reading) {
      Ok(text) -> tokens(text) == expected
      Error(Nil) -> False
    }
  })
}

// --- Readings --------------------------------------------------------------

fn readings_case(name: String, output: BitArray, expected: List(BitArray)) {
  it("readings " <> name, fn() {
    // Act
    let read = readings(output)

    // Assert
    read
    |> should
    |> be_equal(expected)
    |> or_fail_with("Expected the readings")
  })
}

fn reading_tests() {
  let a75 = string.repeat("a", 75)
  let a76 = string.repeat("a", 76)
  let a77 = string.repeat("a", 77)
  let backslashes = from_string(string.repeat("\\\\", 39) <> "b")
  let short_line = from_string("(ab " <> string.repeat("x", 76) <> ")")
  let long_value =
    from_string("({A :b " <> string.repeat("w", 120) <> " :c 1})")
  let escaped_space =
    from_string(
      "{A :b "
      <> string.repeat("x", 70)
      <> "\\ "
      <> string.repeat("y", 10)
      <> "}",
    )
  let delimiters = string.repeat("(", 78) <> "b" <> string.repeat(")", 78)
  group("readings", [
    readings_case("refuse an empty output: it is no node text", <<>>, []),
    readings_case("refuse a text with no newline", <<"(a)":utf8>>, []),
    readings_case("refuse an empty line", <<"\n":utf8>>, []),
    readings_case(
      "give both readings of a full line with no space",
      from_string("(" <> a77 <> "\nb)\n"),
      [from_string("(" <> a77 <> " b)"), from_string("(" <> a77 <> "b)")],
    ),
    readings_case(
      "give one reading of a full line with a space",
      from_string("(a " <> a75 <> "\nb)\n"),
      [from_string("(a " <> a75 <> " b)")],
    ),
    readings_case(
      "drop no space before a space at the next line",
      from_string("(" <> a77 <> "\n b)\n"),
      [from_string("(" <> a77 <> "  b)")],
    ),
    readings_case("read a short line as a dropped space", format(short_line), [
      short_line,
    ]),
    readings_case(
      "refuse a short line whose next line has a space too soon",
      from_string("(ab\nc d)\n"),
      [],
    ),
    readings_case(
      "read an escaped newline as text",
      from_string("({A :b x\\\ny})\n"),
      [from_string("({A :b x\\\ny})")],
    ),
    readings_case(
      "read an escaped space at a break as a space",
      format(escaped_space),
      [escaped_space],
    ),
    readings_case(
      "give one reading of a full last line",
      from_string("(" <> a76 <> ")\n"),
      [from_string("(" <> a76 <> ")")],
    ),
    readings_case(
      "give one reading where a delimiter ends a full line",
      format(from_string(delimiters)),
      [
        from_string(
          string.repeat("(", 78) <> " b" <> string.repeat(")", 77) <> " )",
        ),
      ],
    ),
    readings_case(
      "give both readings where an escaped delimiter ends a full line",
      from_string("(" <> a75 <> "\\)\nb)\n"),
      [
        from_string("(" <> a75 <> "\\) b)"),
        from_string("(" <> a75 <> "\\)b)"),
      ],
    ),
    readings_case(
      "drop the reading that the node writer cannot write",
      from_string("(" <> a76 <> "\\\n))\n"),
      [from_string("(" <> a76 <> "\\))")],
    ),
    readings_case(
      "count a run of backslashes back to the start of the text",
      format(backslashes),
      [backslashes],
    ),
    readings_case(
      "drop the reading that splits a value the node writer writes whole",
      format(long_value),
      [long_value],
    ),
    readings_case(
      "refuse a newline that no backslash escapes and that is no break",
      from_string("({A\nb})\n"),
      [],
    ),
  ])
}

// --- Time -----------------------------------------------------------------

@external(erlang, "erlang", "monotonic_time")
fn monotonic_time(unit: TimeUnit) -> Int

type TimeUnit {
  Millisecond
}

/// A text of 300 nodes, each with a word of 120 bytes, a name of newlines
/// and tabs, a string of escapes, and 40 closing braces: each of them makes
/// lines with no space and breaks inside a token.
fn long_text() -> String {
  let node =
    "{A :b "
    <> string.repeat("w", 120)
    <> " :c "
    <> escaped(string.repeat("x\ty\n", 15))
    <> " :d \""
    <> escaped(string.repeat("é(", 21))
    <> "\" :e "
    <> nested(40)
    <> "}"
  "(" <> join(repeat(node, 300), " ") <> ")"
}

fn time_tests() {
  group("time", [
    it(
      "reads 300 strings of UTF-8 characters and escapes in less than 10 seconds",
      fn() {
        // Arrange
        let node = "{A :d \"" <> escaped(string.repeat("é(", 21)) <> "\"}"
        let dump = from_string("(" <> join(repeat(node, 300), " ") <> ")")
        let output = format(dump)

        // Act
        let started = monotonic_time(Millisecond)
        let read = readings(output)
        let milliseconds = monotonic_time(Millisecond) - started

        // Assert
        #(read == [dump], milliseconds < 10_000)
        |> should
        |> be_equal(#(True, True))
        |> or_fail_with("Expected one reading in less than 10 seconds")
      },
    ),
    it("reads a text of 300 nodes of long tokens in less than 10 seconds", fn() {
      // Arrange
      let dump = from_string(long_text())
      let output = format(dump)

      // Act
      let started = monotonic_time(Millisecond)
      let read = readings(output)
      let milliseconds = monotonic_time(Millisecond) - started
      println(
        "node_dump time: "
        <> to_string(byte_size(dump))
        <> " bytes in "
        <> to_string(milliseconds)
        <> " ms",
      )

      // Assert
      #(read == [dump], milliseconds < 10_000)
      |> should
      |> be_equal(#(True, True))
      |> or_fail_with("Expected one reading in less than 10 seconds")
    }),
  ])
}

// --- The property ----------------------------------------------------------

const property_seeds = [
  20_261_126, 1, 7_777_777, 424_242, 31_337, 65_535, 1_000_003, 271_828, 314_159,
  99_991,
]

const cases_per_seed = 10_000

/// A random node text as PostgreSQL's node writer writes it: a list of
/// nodes whose fields hold each kind of token, with long names, escapes,
/// spaces, newlines, tabs and UTF-8 characters.
fn random_text(random: Random) -> #(String, Random) {
  let #(node, random) = random_node(random, 3)
  #("(" <> node <> ")", random)
}

fn random_node(random: Random, depth: Int) -> #(String, Random) {
  let #(name, random) =
    choose(
      random,
      ["QUERY", "TARGETENTRY", "RANGETBLENTRY", "VAR", "ALIAS"],
      "VAR",
    )
  let #(count, random) = between(random, 1, 8)
  let #(fields, random) = random_fields(random, depth, count, [])
  #("{" <> name <> fields <> "}", random)
}

fn random_fields(
  random: Random,
  depth: Int,
  count: Int,
  fields: List(String),
) -> #(String, Random) {
  case count {
    0 -> #(concat(fields), random)
    _ -> {
      let #(label, random) =
        choose(
          random,
          [":resname", ":colnames", ":location", ":args", ":x"],
          ":x",
        )
      let #(field, random) = case label {
        ":location" -> {
          let #(value, random) = between(random, -1, 99_999)
          #(" :location " <> to_string(value), random)
        }
        _ -> {
          let #(value, random) = random_value(random, depth)
          #(" " <> label <> " " <> value, random)
        }
      }
      let #(datum, random) = between(random, 0, 9)
      let field = case datum {
        0 -> field <> " :constvalue 4 [ 1 0 0 0 ]"
        _ -> field
      }
      random_fields(random, depth, count - 1, [field, ..fields])
    }
  }
}

fn random_value(random: Random, depth: Int) -> #(String, Random) {
  let #(kind, random) = between(random, 0, 11)
  case kind, depth > 0 {
    0, True -> random_node(random, depth - 1)
    1, True -> {
      let #(count, random) = between(random, 0, 4)
      random_items(random, depth - 1, count, [])
    }
    2, _ ->
      choose(random, ["<>", "\"\"", "true", "false", "(i 1 2)", "(b 3)"], "<>")
    3, _ | 4, _ -> {
      let #(name, random) = random_name(random)
      #(escaped(name), random)
    }
    5, _ | 6, _ -> {
      let #(name, random) = random_name(random)
      #("\"" <> escaped(name) <> "\"", random)
    }
    7, _ -> {
      let #(size, random) = between(random, 1, 120)
      #("1." <> string.repeat("0", size), random)
    }
    _, _ -> {
      let #(value, random) = between(random, -2_147_483_648, 4_294_967_295)
      #(to_string(value), random)
    }
  }
}

fn random_items(
  random: Random,
  depth: Int,
  count: Int,
  items: List(String),
) -> #(String, Random) {
  case count {
    0 ->
      case items {
        [] -> #("<>", random)
        _ -> #("(" <> join(items, " ") <> ")", random)
      }
    _ -> {
      let #(item, random) = random_value(random, depth)
      random_items(random, depth, count - 1, [item, ..items])
    }
  }
}

fn random_name(random: Random) -> #(String, Random) {
  let #(size, random) = between(random, 1, 63)
  random_characters(random, size, [])
}

fn random_characters(
  random: Random,
  count: Int,
  characters: List(String),
) -> #(String, Random) {
  case count {
    0 -> #(concat(characters), random)
    _ -> {
      let #(character, random) =
        choose(
          random,
          [
            "a",
            "z",
            " ",
            "(",
            ")",
            "{",
            "}",
            "\\",
            "\n",
            "\t",
            "é",
            "\"",
            ":",
            "1",
          ],
          "a",
        )
      random_characters(random, count - 1, [character, ..characters])
    }
  }
}

/// Runs the cases of one seed: gives the number of cases, the cases whose
/// text is not among its readings or that have more than one reading with
/// no ambiguous line, and the number of cases with an ambiguous line.
fn run_seed(seed: Int) -> #(Int, List(String), Int) {
  let #(_, failures, ambiguous) =
    fold(repeat(Nil, cases_per_seed), #(random.new(seed), [], 0), fn(state, _) {
      let #(random, failures, ambiguous) = state
      let #(text, random) = random_text(random)
      let dump = from_string(text)
      let output = format(dump)
      let read = readings(output)
      let is_ambiguous = length(read) > 1
      let failures = case
        reads_back(read, dump),
        is_ambiguous
        && !has_ambiguous_line(dump)
        && !string.contains(text, "\\\n")
      {
        True, False -> failures
        False, _ -> [
          "missing (valid "
            <> string.inspect(valid_prefix(text <> " "))
            <> ") "
            <> text,
          ..failures
        ]
        True, True -> ["unexplained " <> text, ..failures]
      }
      let ambiguous = case is_ambiguous {
        True -> ambiguous + 1
        False -> ambiguous
      }
      #(random, failures, ambiguous)
    })
  #(cases_per_seed, failures, ambiguous)
}

fn property_case(seed: Int) {
  it(
    "each of "
      <> to_string(cases_per_seed)
      <> " random texts of the seed "
      <> to_string(seed)
      <> " reads back exactly",
    fn() {
      // Act
      let #(cases, failures, ambiguous) = run_seed(seed)
      println(
        "node_dump property: seed "
        <> to_string(seed)
        <> ", "
        <> to_string(cases)
        <> " cases, "
        <> to_string(ambiguous)
        <> " with two readings of a line break",
      )

      // Assert
      failures
      |> should
      |> be_equal([])
      |> or_fail_with("Expected each text among its readings")
    },
  )
}

/// 10 seeds of 10,000 cases: 100,000 random texts.
fn property_tests() {
  group("property", map(property_seeds, property_case))
}
