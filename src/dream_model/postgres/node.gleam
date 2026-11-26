//// A reader for PostgreSQL's node text format: the text that
//// `nodeToString` writes, and that `debug_print_rewritten` sends in a LOG
//// notice.
////
//// The format has five kinds of value:
////
//// - a node: `{NAME :field value :field value}`
//// - a list: `(value value)`
//// - a list of numbers: `(b 1 2)` is a Bitmapset, `(i 1 2)` a list of
////   integers, `(o 1 2)` a list of oids, `(x 1 2)` a list of transaction ids
//// - `<>`, which is NULL, an empty list or an empty string
//// - a token: anything else, for example `23`, `true` or `"name"`
////
//// A backslash makes the next character part of the token, so a name can
//// hold spaces, braces, parentheses and newlines. A name that starts with
//// `:` is not escaped, so this reader takes the first token after a field
//// name as the field's value, the same as PostgreSQL's own reader, which
//// knows each field.

import gleam/bit_array
import gleam/dict.{type Dict, delete, get, insert, map_values, new}
import gleam/int.{to_string}
import gleam/list.{drop, length, map, reverse, take_while}
import gleam/result.{replace_error, try, unwrap}
import gleam/string.{
  from_utf_codepoints, starts_with, to_utf_codepoints, utf_codepoint_to_int,
}

/// One value of the node text format.
pub type Node {
  /// A node, `{NAME :field value ...}`. A field with more than one token
  /// (for example `:constvalue 4 [ 1 0 0 0 ]`) holds a `NodeList` of them.
  Record(name: String, fields: Dict(String, Node))
  /// A list, `(value value ...)`.
  NodeList(items: List(Node))
  /// A list of numbers, `(b 1 2)`.
  IntegerList(kind: IntegerListKind, items: List(Int))
  /// A token, with its escapes removed and without its quotes.
  Token(text: String)
  /// `<>`
  Empty
}

/// The kind of a list of numbers.
pub type IntegerListKind {
  /// `(b ...)`, a Bitmapset
  Bitmapset
  /// `(i ...)`, a list of integers
  Integers
  /// `(o ...)`, a list of oids
  Oids
  /// `(x ...)`, a list of transaction ids
  TransactionIds
}

/// Why the text cannot be read.
pub type ParseError {
  /// The text ends inside a node or a list.
  UnexpectedEnd
  /// A token is in a place where the format does not allow it.
  UnexpectedToken(token: String)
  /// A list of numbers holds something that is not a number.
  NotAnInteger(token: String)
}

type Token {
  OpenNode
  CloseNode
  OpenList
  CloseList
  /// `raw` is the token as written, `text` the token without escapes and
  /// quotes.
  Word(raw: String, text: String)
  /// A token that starts with a quote and does not end with a quote of its
  /// own. PostgreSQL's `outToken` puts a backslash before a quote at the
  /// start of a name, so only a string starts with a quote, and a string
  /// always ends with one.
  Unclosed(raw: String)
}

type CharacterClass {
  Space
  Delimiter(token: Token)
  Backslash
  Other
}

/// Reads one value from node text.
pub fn parse(text: String) -> Result(Node, ParseError) {
  let tokens = tokenize(to_utf_codepoints(text), [])
  use #(value, rest) <- try(parse_value(tokens))
  case rest {
    [] -> Ok(value)
    [token, ..] -> Error(UnexpectedToken(token_to_string(token)))
  }
}

/// Returns the tokens of node text as they are written, for example
/// `["{", "QUERY", ":a", "1", "}"]`. Spaces and newlines between tokens are
/// not tokens.
pub fn tokens(text: String) -> List(String) {
  tokenize(to_utf_codepoints(text), []) |> map(token_to_string)
}

/// True when the tokens of `text`, without its last token, can start node
/// text as PostgreSQL's node writer (src/backend/nodes/outfuncs.c) writes
/// it. The last token can go on after the end of `text`, so it is not
/// checked. The rules are those of the writer, not of this reader:
///
/// - a field label is followed by exactly one value: a token, `<>`, a node
///   or a list;
/// - `:constvalue` is followed by `<>`, or by a length and its bytes in
///   brackets (`outDatum`);
/// - `:eclass` and `:rinfos` are followed by integers
///   (`_outForeignKeyOptInfo`);
/// - a node can have words between its name and its first label
///   (`_outA_Expr`, `_outA_Const`);
/// - the fields of an extensible node are not checked
///   (`_outExtensibleNode`);
/// - a token that starts with a quote ends with a quote of its own.
pub fn valid_prefix(text: String) -> Bool {
  let all = tokenize(to_utf_codepoints(text), [])
  let checked = list.take(all, length(all) - 1)
  check_tokens(checked, [Top]) |> result.is_ok
}

/// The node writer's rules (see `valid_prefix`) checked on text that comes
/// in pieces: the places after the tokens so far, and the bytes of the
/// last token, which the next piece can go on.
pub opaque type Writer {
  Writer(places: List(Place), partial: BitArray)
}

/// A writer before any text.
pub fn writer() -> Writer {
  Writer(places: [Top], partial: <<>>)
}

/// Checks each token that ends in `bytes`, after the text so far. A token
/// that can go on is kept for the next piece. `bytes` can end inside a
/// UTF-8 character.
pub fn feed(writer: Writer, bytes: BitArray) -> Result(Writer, Nil) {
  let buffer = bit_array.append(writer.partial, bytes)
  use #(text, rest) <- try(utf8_prefix(buffer, 0))
  let all = tokenize(to_utf_codepoints(text), [])
  let #(complete, open) = case ends_token(text), reverse(all) {
    True, _ | _, [] -> #(all, <<>>)
    False, [last, ..before] -> #(
      reverse(before),
      bit_array.from_string(token_to_string(last)),
    )
  }
  use places <- try(check_tokens(complete, writer.places))
  Ok(Writer(places:, partial: bit_array.append(open, rest)))
}

/// True when the text fed to the writer is whole node text: its last
/// token follows the rules, and each node and each list is closed.
pub fn finished(writer: Writer) -> Bool {
  case bit_array.to_string(writer.partial) {
    Ok(text) ->
      check_tokens(tokenize(to_utf_codepoints(text), []), writer.places)
      == Ok([])
    Error(Nil) -> False
  }
}

/// The bytes as UTF-8 text, and at most 3 bytes at the end that are not
/// UTF-8 yet: the start of a character that the next piece completes. Other
/// bytes that are not UTF-8 give `Error(Nil)`.
fn utf8_prefix(bytes: BitArray, cut: Int) -> Result(#(String, BitArray), Nil) {
  let size = bit_array.byte_size(bytes) - cut
  case cut > 3 {
    True -> Error(Nil)
    False ->
      case bit_array.slice(bytes, 0, size) |> result.try(bit_array.to_string) {
        Ok(text) ->
          Ok(#(text, bit_array.slice(bytes, size, cut) |> unwrap(<<>>)))
        Error(Nil) -> utf8_prefix(bytes, cut + 1)
      }
  }
}

/// True when the last character of `text` ends a token: a space, a
/// newline, a tab or a delimiter that no backslash escapes.
fn ends_token(text: String) -> Bool {
  let characters = reverse(to_utf_codepoints(text))
  case characters {
    [] -> True
    [last, ..before] ->
      case classify(last) {
        Space | Delimiter(_) -> even_backslashes(before)
        Backslash | Other -> False
      }
  }
}

/// Where a token of node text is.
type Place {
  /// The first value of the text.
  Top
  /// After `{`: the name of the node.
  NodeName
  /// In a node, before its first label: words or a label.
  BeforeLabel
  /// In a node, after a value: a label or `}`.
  AfterValue
  /// After a label: its value.
  Value(label: String)
  /// After `:constvalue N`: the `[`.
  DatumOpen
  /// In `[ ... ]`: bytes or `]`.
  DatumBytes
  /// After `:eclass` or `:rinfos`: integers, a label or `}`.
  IntegerRun
  /// After `(`: the kind of a list of numbers, an item or `)`.
  ListStart
  /// In a list: an item or `)`.
  ListItems
  /// In a list of numbers: numbers or `)`.
  NumberItems
  /// In an extensible node, at a depth of nesting.
  Unchecked(depth: Int)
}

/// The places after the tokens, or `Error(Nil)` when a token breaks a
/// rule.
fn check_tokens(
  tokens: List(Token),
  places: List(Place),
) -> Result(List(Place), Nil) {
  case tokens, places {
    [], _ -> Ok(places)
    [token, ..rest], [place, ..outer] ->
      step(token, place, outer) |> try(check_tokens(rest, _))
    [_, ..], [] -> Error(Nil)
  }
}

/// The places after `token` at `place`, with `outer` the places around it.
fn step(
  token: Token,
  place: Place,
  outer: List(Place),
) -> Result(List(Place), Nil) {
  case place, token {
    _, Unclosed(_) -> Error(Nil)
    Unchecked(depth), OpenNode | Unchecked(depth), OpenList ->
      Ok([Unchecked(depth + 1), ..outer])
    Unchecked(0), CloseNode -> Ok(outer)
    Unchecked(depth), CloseNode | Unchecked(depth), CloseList ->
      Ok([Unchecked(depth - 1), ..outer])
    Unchecked(_), Word(..) -> Ok([place, ..outer])
    NodeName, Word(raw: "EXTENSIBLENODE", ..) -> Ok([Unchecked(0), ..outer])
    NodeName, Word(..) -> Ok([BeforeLabel, ..outer])
    BeforeLabel, Word(raw: ":" <> label, ..) if label != "" ->
      Ok([label_place(label), ..outer])
    BeforeLabel, Word(..) -> Ok([BeforeLabel, ..outer])
    BeforeLabel, CloseNode | AfterValue, CloseNode | IntegerRun, CloseNode ->
      Ok(outer)
    AfterValue, Word(raw: ":" <> label, ..)
    | IntegerRun, Word(raw: ":" <> label, ..)
      if label != ""
    -> Ok([label_place(label), ..outer])
    IntegerRun, Word(raw:, ..) -> number_place(raw, IntegerRun, outer)
    Value("constvalue"), Word(raw: "<>", ..) -> Ok([AfterValue, ..outer])
    Value("constvalue"), Word(raw:, ..) -> number_place(raw, DatumOpen, outer)
    DatumOpen, Word(raw: "[", ..) -> Ok([DatumBytes, ..outer])
    DatumBytes, Word(raw: "]", ..) -> Ok([AfterValue, ..outer])
    DatumBytes, Word(raw:, ..) -> number_place(raw, DatumBytes, outer)
    Value(_), _ -> value_step(token, [AfterValue, ..outer])
    Top, _ -> value_step(token, outer)
    ListStart, Word(raw: "i", ..)
    | ListStart, Word(raw: "o", ..)
    | ListStart, Word(raw: "x", ..)
    | ListStart, Word(raw: "b", ..)
    -> Ok([NumberItems, ..outer])
    ListStart, CloseList | ListItems, CloseList | NumberItems, CloseList ->
      Ok(outer)
    ListStart, _ | ListItems, _ -> value_step(token, [ListItems, ..outer])
    NumberItems, Word(raw:, ..) -> number_place(raw, NumberItems, outer)
    _, _ -> Error(Nil)
  }
}

/// A value: a token, `<>`, a node or a list. `after` is where the text
/// goes on after the value.
fn value_step(token: Token, after: List(Place)) -> Result(List(Place), Nil) {
  case token {
    Word(..) -> Ok(after)
    OpenNode -> Ok([NodeName, ..after])
    OpenList -> Ok([ListStart, ..after])
    CloseNode | CloseList | Unclosed(_) -> Error(Nil)
  }
}

fn label_place(label: String) -> Place {
  case label {
    "eclass" | "rinfos" -> IntegerRun
    _ -> Value(label)
  }
}

fn number_place(
  raw: String,
  next: Place,
  outer: List(Place),
) -> Result(List(Place), Nil) {
  int.parse(raw) |> result.replace([next, ..outer])
}

/// Returns a readable message for a parse error.
pub fn parse_error_to_string(error: ParseError) -> String {
  case error {
    UnexpectedEnd -> "the node text ends too early"
    UnexpectedToken(token) ->
      "unexpected token " <> token <> " in the node text"
    NotAnInteger(token) -> token <> " in a list of numbers is not a number"
  }
}

/// Returns a field of a node, or `Empty` when the value is not a node or
/// has no such field.
pub fn get_field(node: Node, name: String) -> Node {
  case node {
    Record(fields:, ..) -> get(fields, name) |> unwrap(Empty)
    _ -> Empty
  }
}

/// Returns an item of a list by its position from 0, or `Empty` when there
/// is no such item.
pub fn get_item(node: Node, index: Int) -> Node {
  items(node)
  |> drop(index)
  |> list.first
  |> unwrap(Empty)
}

/// Returns the items of a list. `Empty` is the empty list, and any other
/// single value is a list of one item, the same as PostgreSQL writes a list
/// of one node.
pub fn items(node: Node) -> List(Node) {
  case node {
    NodeList(items) -> items
    Empty -> []
    IntegerList(items:, ..) -> map(items, fn(item) { Token(to_string(item)) })
    _ -> [node]
  }
}

/// Returns the numbers of a list of numbers, or `[]` for any other value.
pub fn integers(node: Node) -> List(Int) {
  case node {
    IntegerList(items:, ..) -> items
    _ -> []
  }
}

/// Returns the name of a node, for example `"VAR"`, or `""` when the value
/// is not a node.
pub fn node_name(node: Node) -> String {
  case node {
    Record(name:, ..) -> name
    _ -> ""
  }
}

/// Returns the text of a token, or `""` when the value is not a token.
pub fn text(node: Node) -> String {
  case node {
    Token(text) -> text
    _ -> ""
  }
}

/// Returns the number in a token.
pub fn integer(node: Node) -> Result(Int, Nil) {
  int.parse(text(node))
}

/// Returns the value with every `location` field removed, at every depth.
/// Two expressions that differ only in where they are in the SQL text are
/// equal after this.
pub fn remove_locations(node: Node) -> Node {
  case node {
    Record(name:, fields:) ->
      Record(
        name:,
        fields: delete(fields, "location")
          |> map_values(fn(_name, value) { remove_locations(value) }),
      )
    NodeList(items) -> NodeList(map(items, remove_locations))
    _ -> node
  }
}

// --- Tokens ----------------------------------------------------------------

fn tokenize(
  characters: List(UtfCodepoint),
  tokens: List(Token),
) -> List(Token) {
  case characters {
    [] -> reverse(tokens)
    [character, ..rest] -> tokenize_from(character, rest, tokens)
  }
}

fn tokenize_from(
  character: UtfCodepoint,
  rest: List(UtfCodepoint),
  tokens: List(Token),
) -> List(Token) {
  case classify(character) {
    Space -> tokenize(rest, tokens)
    Delimiter(token) -> tokenize(rest, [token, ..tokens])
    Backslash | Other -> read_word([character, ..rest], [], [], tokens)
  }
}

fn read_word(
  characters: List(UtfCodepoint),
  raw: List(UtfCodepoint),
  text: List(UtfCodepoint),
  tokens: List(Token),
) -> List(Token) {
  case characters {
    [] -> tokenize([], [make_word(raw, text), ..tokens])
    [character, ..rest] -> read_word_from(character, rest, raw, text, tokens)
  }
}

fn read_word_from(
  character: UtfCodepoint,
  rest: List(UtfCodepoint),
  raw: List(UtfCodepoint),
  text: List(UtfCodepoint),
  tokens: List(Token),
) -> List(Token) {
  case classify(character), rest {
    Backslash, [escaped, ..after] ->
      read_word(after, [escaped, character, ..raw], [escaped, ..text], tokens)
    Backslash, [] | Other, _ ->
      read_word(rest, [character, ..raw], [character, ..text], tokens)
    Space, _ | Delimiter(_), _ ->
      tokenize([character, ..rest], [make_word(raw, text), ..tokens])
  }
}

/// `raw` and `text` hold the characters in reverse order. A token that
/// starts with a quote is a string: its text is without the first and the
/// last character, and the last character is a quote that no backslash
/// escapes.
fn make_word(raw: List(UtfCodepoint), text: List(UtfCodepoint)) -> Token {
  let written = from_utf_codepoints(reverse(raw))
  case starts_with(written, "\""), raw {
    False, _ -> Word(raw: written, text: from_utf_codepoints(reverse(text)))
    True, [last, _, ..] -> {
      let closed =
        utf_codepoint_to_int(last) == 34 && even_backslashes(drop(raw, 1))
      case closed {
        True ->
          Word(
            raw: written,
            text: text |> drop(1) |> reverse |> drop(1) |> from_utf_codepoints,
          )
        False -> Unclosed(written)
      }
    }
    True, _ -> Unclosed(written)
  }
}

/// True when the run of backslashes at the start of `characters` is even.
fn even_backslashes(characters: List(UtfCodepoint)) -> Bool {
  let run =
    take_while(characters, fn(character) {
      utf_codepoint_to_int(character) == 92
    })
  length(run) % 2 == 0
}

fn classify(character: UtfCodepoint) -> CharacterClass {
  case utf_codepoint_to_int(character) {
    32 | 10 | 9 -> Space
    123 -> Delimiter(OpenNode)
    125 -> Delimiter(CloseNode)
    40 -> Delimiter(OpenList)
    41 -> Delimiter(CloseList)
    92 -> Backslash
    _ -> Other
  }
}

fn token_to_string(token: Token) -> String {
  case token {
    OpenNode -> "{"
    CloseNode -> "}"
    OpenList -> "("
    CloseList -> ")"
    Word(raw:, ..) | Unclosed(raw) -> raw
  }
}

fn is_field_name(token: Token) -> Bool {
  case token {
    Word(raw: ":" <> name, ..) -> name != ""
    _ -> False
  }
}

// --- Values ----------------------------------------------------------------

fn parse_value(
  tokens: List(Token),
) -> Result(#(Node, List(Token)), ParseError) {
  case tokens {
    [] -> Error(UnexpectedEnd)
    [OpenNode, Word(text: name, ..), ..rest] -> parse_fields(rest, name, new())
    [OpenList, ..rest] -> parse_items(rest, [])
    [Word(raw: "<>", ..), ..rest] -> Ok(#(Empty, rest))
    [Word(text:, ..), ..rest] -> Ok(#(Token(text), rest))
    [token, ..] -> Error(UnexpectedToken(token_to_string(token)))
  }
}

fn parse_fields(
  tokens: List(Token),
  name: String,
  fields: Dict(String, Node),
) -> Result(#(Node, List(Token)), ParseError) {
  case tokens {
    [CloseNode, ..rest] -> Ok(#(Record(name:, fields:), rest))
    [Word(raw: ":" <> field, ..), ..rest] if field != "" -> {
      use #(value, rest) <- try(parse_field_value(rest))
      parse_fields(rest, name, insert(fields, field, value))
    }
    [] -> Error(UnexpectedEnd)
    [token, ..] -> Error(UnexpectedToken(token_to_string(token)))
  }
}

/// The first token after a field name is always a value, even when it
/// starts with `:`. More tokens belong to the same field until the next
/// field name or the end of the node.
fn parse_field_value(
  tokens: List(Token),
) -> Result(#(Node, List(Token)), ParseError) {
  case tokens {
    [CloseNode, ..] -> Ok(#(Empty, tokens))
    _ -> {
      use #(first, rest) <- try(parse_value(tokens))
      use #(more, rest) <- try(parse_more_values(rest, []))
      Ok(#(combine_values(first, more), rest))
    }
  }
}

fn combine_values(first: Node, more: List(Node)) -> Node {
  case more {
    [] -> first
    _ -> NodeList([first, ..more])
  }
}

fn parse_more_values(
  tokens: List(Token),
  values: List(Node),
) -> Result(#(List(Node), List(Token)), ParseError) {
  case tokens {
    [CloseNode, ..] | [] -> Ok(#(reverse(values), tokens))
    [token, ..] -> parse_more_values_from(token, tokens, values)
  }
}

fn parse_more_values_from(
  token: Token,
  tokens: List(Token),
  values: List(Node),
) -> Result(#(List(Node), List(Token)), ParseError) {
  case is_field_name(token) {
    True -> Ok(#(reverse(values), tokens))
    False -> {
      use #(value, rest) <- try(parse_value(tokens))
      parse_more_values(rest, [value, ..values])
    }
  }
}

fn parse_items(
  tokens: List(Token),
  items: List(Node),
) -> Result(#(Node, List(Token)), ParseError) {
  case tokens, items {
    [CloseList, ..rest], _ -> Ok(#(NodeList(reverse(items)), rest))
    [Word(raw: "b", ..), ..rest], [] -> parse_integers(rest, Bitmapset, [])
    [Word(raw: "i", ..), ..rest], [] -> parse_integers(rest, Integers, [])
    [Word(raw: "o", ..), ..rest], [] -> parse_integers(rest, Oids, [])
    [Word(raw: "x", ..), ..rest], [] -> parse_integers(rest, TransactionIds, [])
    _, _ -> {
      use #(item, rest) <- try(parse_value(tokens))
      parse_items(rest, [item, ..items])
    }
  }
}

fn parse_integers(
  tokens: List(Token),
  kind: IntegerListKind,
  numbers: List(Int),
) -> Result(#(Node, List(Token)), ParseError) {
  case tokens {
    [CloseList, ..rest] ->
      Ok(#(IntegerList(kind:, items: reverse(numbers)), rest))
    [Word(raw:, ..), ..rest] -> {
      use number <- try(int.parse(raw) |> replace_error(NotAnInteger(raw)))
      parse_integers(rest, kind, [number, ..numbers])
    }
    [] -> Error(UnexpectedEnd)
    [token, ..] -> Error(NotAnInteger(token_to_string(token)))
  }
}
