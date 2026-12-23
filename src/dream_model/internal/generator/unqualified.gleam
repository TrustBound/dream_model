//// Writes the imports of a generated module, and imports each name bare
//// when the bare name clashes with no other name.
////
//// The generator writes the code of a module with the module before each
//// imported name, for example `query.query`. `unqualify` finds each such name
//// in the code, but not in strings and comments. It imports the name bare,
//// as in `import dream_postgres/query.{query}`, and removes the module
//// from each use of the name. A name keeps its module when the bare name
//// would clash:
////
//// - the code already uses the bare name. This is a name that comes from
////   SQL, for example the function `query` of a file `query.sql`, a
////   parameter, a field or a type. It can also be a name of the code
////   itself, for example a variable.
//// - two imports give the same name. Then both keep their module, so the
////   order of the imports never changes the code.
////
//// A name that is the same as the alias of a module, such as `query` of
//// `dream_postgres/query`, is imported bare too: Gleam keeps modules and
//// values apart.
////
//// Gleam keeps types and values apart. Thus a type `Error` does not clash
//// with the constructor `Error` of the prelude.

import gleam/list.{
  any, append, count, drop, filter, filter_map, flat_map, fold, map, reverse,
  sort, split, split_while, unique,
}
import gleam/set.{type Set, from_list, insert, new}
import gleam/string.{compare, concat, contains, join, slice, to_graphemes}

/// A module that a generated module can import.
pub type Import {
  Import(
    /// The module, for example `dream_postgres/codec`.
    path: String,
    /// The name before the `.` in the code, for example `codec`.
    alias: String,
    /// The names with a capital letter that the code uses only as a
    /// constructor, for example `SchemaFingerprint`.
    constructors: List(String),
    /// The names with a capital letter that the code uses as a type and as
    /// a constructor, for example the record `User` of another model. Each
    /// other name with a capital letter is a type.
    records: List(String),
  )
}

type Namespace {
  TypeNamespace
  ValueNamespace
}

type Token {
  /// Text that `unqualify` does not change: strings, comments, spaces, signs
  /// and the names after a `.` of a field.
  Code(String)
  /// A name with no module before it.
  Bare(String)
  /// A name with the alias of an import before it.
  Qualified(alias: String, name: String)
}

/// The constructors of the prelude. They are no types, so they do not
/// clash with an imported type.
const prelude_constructors = ["Ok", "Error", "True", "False"]

const name_characters =
  "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_"

const uppercase_letters = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"

const digits = "0123456789"

/// Returns the import line of each module that the code uses, in the order
/// of `imports`, and the code with the bare names.
pub fn unqualify(
  code: String,
  imports: List(Import),
) -> #(List(String), String) {
  let aliases = map(imports, get_import_alias)
  let tokens = lex(to_graphemes(code), aliases, False, [])
  let taken = fold(tokens, new(), add_bare)
  let references = flat_map(imports, get_references(_, tokens))
  let offered = flat_map(references, get_reference_keys)
  let bare =
    filter(references, is_available_reference(_, taken, offered))
    |> map(get_reference_key)
    |> from_list
  let lines = filter_map(imports, format_import_line(_, tokens, bare))
  let text =
    map(tokens, format_token_text(_, bare))
    |> concat
  #(lines, text)
}

pub fn format_module_import(entry: #(String, String)) {
  let constructors = case entry.1 {
    "boot_check" -> ["SchemaFingerprint"]
    _ -> []
  }
  Import(path: entry.0, alias: entry.1, constructors:, records: [])
}

// --- Choice ----------------------------------------------------------------

/// The names of an import that the code uses, sorted, with their
/// namespaces.
fn get_references(
  entry: Import,
  tokens: List(Token),
) -> List(#(Import, String, List(Namespace))) {
  get_used_names(entry, tokens)
  |> map(get_reference(_, entry))
}

fn get_used_names(entry: Import, tokens: List(Token)) -> List(String) {
  filter_map(tokens, find_qualified_name(_, entry))
  |> unique
  |> sort(compare)
}

/// The keys of a name in each of its namespaces.
fn get_keys(
  name: String,
  namespaces: List(Namespace),
) -> List(#(Namespace, String)) {
  map(namespaces, get_key(_, name))
}

fn add_bare(
  taken: Set(#(Namespace, String)),
  token: Token,
) -> Set(#(Namespace, String)) {
  case token {
    Bare(name) ->
      // fold supplies the set and namespace. Insert the same name into each namespace.
      fold(get_bare_namespaces(name), taken, fn(taken, namespace) {
        add_namespace(taken, namespace, name)
      })
    _ -> taken
  }
}

/// The namespaces of a name that the code uses with no module. A name with
/// a capital letter is a type or a constructor; only the constructors of
/// the prelude are surely no types.
fn get_bare_namespaces(name: String) -> List(Namespace) {
  case is_capitalised(name), list.contains(prelude_constructors, name) {
    False, _ | True, True -> [ValueNamespace]
    True, False -> [TypeNamespace, ValueNamespace]
  }
}

fn get_imported_namespaces(entry: Import, name: String) -> List(Namespace) {
  let is_constructor = list.contains(entry.constructors, name)
  let is_record = list.contains(entry.records, name)
  get_name_namespaces(name, is_constructor, is_record)
}

fn is_capitalised(name: String) -> Bool {
  contains(uppercase_letters, slice(name, 0, 1))
}

// --- Output ----------------------------------------------------------------

fn format_import_line(
  entry: Import,
  tokens: List(Token),
  bare: Set(#(String, String)),
) -> Result(String, Nil) {
  format_import_names(entry, tokens, bare)
}

fn format_token_text(token: Token, bare: Set(#(String, String))) -> String {
  format_token(token, bare)
}

// --- Tokens ----------------------------------------------------------------

/// Splits Gleam code into tokens. `after_dot` is True after a `.` that is
/// not part of `..`: the name that follows it is a field or a name of a
/// module.
fn lex(
  characters: List(String),
  aliases: List(String),
  after_dot: Bool,
  tokens: List(Token),
) -> List(Token) {
  parse_tokens(characters, tokens, aliases, after_dot)
}

/// The token of a name, and the characters after it.
fn get_name_token(
  word: String,
  rest: List(String),
  aliases: List(String),
  after_dot: Bool,
) -> #(Token, List(String)) {
  let is_number = contains(digits, slice(word, 0, 1))
  let is_qualified = is_qualified_name(rest, aliases, word)
  get_word_token(is_number, after_dot, is_qualified, word, rest)
}

fn parse_name(characters: List(String)) -> #(String, List(String)) {
  let #(word, rest) = split_while(characters, contains(name_characters, _))
  #(concat(word), rest)
}

/// Consume escaped pairs together. The closing quote, when present,
/// belongs to the string rather than the following token.
fn parse_string(
  characters: List(String),
  taken: List(String),
) -> #(String, List(String)) {
  case characters {
    ["\\", character, ..rest] -> parse_string(rest, [character, "\\", ..taken])
    [character, ..rest] if character != "\"" ->
      parse_string(rest, [character, ..taken])
    end -> format_string_token(end, taken)
  }
}

fn get_import_alias(entry: Import) {
  entry.alias
}

fn matches_key(other: #(Namespace, String), key: #(Namespace, String)) {
  other == key
}

fn is_name_taken(key: #(Namespace, String), taken, offered) -> Bool {
  set.contains(taken, key) || count(offered, matches_key(_, key)) > 1
}

fn is_available_reference(
  reference: #(Import, String, List(Namespace)),
  taken,
  offered,
) -> Bool {
  !any(get_keys(reference.1, reference.2), is_name_taken(_, taken, offered))
}

fn get_reference_key(reference: #(Import, String, List(Namespace))) {
  #({ reference.0 }.alias, reference.1)
}

fn get_reference(name, entry) {
  #(entry, name, get_imported_namespaces(entry, name))
}

fn find_qualified_name(token, entry: Import) {
  case token {
    Qualified(alias:, name:) if alias == entry.alias -> Ok(name)
    _ -> Error(Nil)
  }
}

fn get_key(namespace, name) {
  #(namespace, name)
}

fn is_type_import(name, entry) -> Bool {
  list.contains(get_imported_namespaces(entry, name), TypeNamespace)
}

fn format_type_name(name) {
  "type " <> name
}

fn is_value_import(name, entry) -> Bool {
  list.contains(get_imported_namespaces(entry, name), ValueNamespace)
}

fn get_name_namespaces(
  name: String,
  is_constructor: Bool,
  is_record: Bool,
) -> List(Namespace) {
  case is_capitalised(name), is_constructor, is_record {
    False, _, _ | True, True, _ -> [ValueNamespace]
    True, False, True -> [TypeNamespace, ValueNamespace]
    True, False, False -> [TypeNamespace]
  }
}

fn format_import_names(
  entry: Import,
  tokens: List(Token),
  bare: Set(#(String, String)),
) -> Result(String, Nil) {
  case get_used_names(entry, tokens) {
    [] -> Error(Nil)
    names -> {
      let bare_names = filter(names, is_bare_name(_, bare, entry))
      let types =
        filter(bare_names, is_type_import(_, entry))
        |> map(format_type_name)
      let values = filter(bare_names, is_value_import(_, entry))
      format_used_imports(types, values, entry)
    }
  }
}

fn format_used_imports(
  types: List(String),
  values: List(String),
  entry: Import,
) {
  case append(types, values) {
    [] -> Ok("import " <> entry.path)
    items -> Ok("import " <> entry.path <> ".{" <> join(items, ", ") <> "}")
  }
}

fn format_token(token: Token, bare: Set(#(String, String))) -> String {
  case token {
    Code(text) | Bare(text) -> text
    Qualified(alias:, name:) -> format_qualified_name(alias, name, bare)
  }
}

fn format_qualified_name(alias, name, bare: Set(#(String, String))) -> String {
  case set.contains(bare, #(alias, name)) {
    True -> name
    False -> alias <> "." <> name
  }
}

fn parse_tokens(
  characters: List(String),
  tokens: List(Token),
  aliases: List(String),
  after_dot: Bool,
) -> List(Token) {
  case characters {
    [] -> reverse(tokens)
    ["\"", ..rest] -> parse_literal_token(rest, aliases, tokens)
    ["/", "/", ..rest] -> parse_comment_token(rest, aliases, tokens)
    [".", ..] -> parse_dots(characters, aliases, tokens)
    [character, ..rest] ->
      parse_token_start(character, rest, characters, aliases, after_dot, tokens)
  }
}

fn parse_token_start(
  character: String,
  rest: List(String),
  characters: List(String),
  aliases: List(String),
  after_dot: Bool,
  tokens: List(Token),
) -> List(Token) {
  case contains(name_characters, character) {
    True -> {
      let #(word, rest) = parse_name(characters)
      let #(token, rest) = get_name_token(word, rest, aliases, after_dot)
      lex(rest, aliases, False, [token, ..tokens])
    }
    False -> lex(rest, aliases, False, [Code(character), ..tokens])
  }
}

fn get_word_token(
  is_number: Bool,
  after_dot: Bool,
  is_qualified: Bool,
  word: String,
  rest: List(String),
) -> #(Token, List(String)) {
  case is_bare_number(is_number, after_dot), is_qualified {
    True, _ -> #(Code(word), rest)
    False, True -> parse_qualified_name(rest, word)
    False, False -> #(Bare(word), rest)
  }
}

fn is_qualified_name(
  rest: List(String),
  aliases: List(String),
  word: String,
) -> Bool {
  case rest {
    [".", next, ..] ->
      list.contains(aliases, word) && contains(name_characters, next)
    _ -> False
  }
}

fn parse_literal_token(
  rest: List(String),
  aliases: List(String),
  tokens: List(Token),
) -> List(Token) {
  let #(literal, rest) = parse_string(rest, ["\""])
  lex(rest, aliases, False, [Code(literal), ..tokens])
}

fn parse_comment_token(
  rest: List(String),
  aliases: List(String),
  tokens: List(Token),
) -> List(Token) {
  let #(line, rest) = split_while(rest, is_line_character)
  let comment = "//" <> concat(line)
  lex(rest, aliases, False, [Code(comment), ..tokens])
}

fn is_bare_number(is_number: Bool, after_dot: Bool) -> Bool {
  is_number || after_dot
}

fn parse_qualified_name(rest: List(String), word: String) {
  let #(name, after) = parse_name(drop(rest, 1))
  #(Qualified(alias: word, name:), after)
}

fn get_reference_keys(reference: #(Import, String, List(Namespace))) {
  get_keys(reference.1, reference.2)
}

fn add_namespace(taken: Set(#(Namespace, String)), namespace: Namespace, name) {
  insert(taken, #(namespace, name))
}

fn is_bare_name(name, bare: Set(#(String, String)), entry: Import) -> Bool {
  set.contains(bare, #(entry.alias, name))
}

fn format_string_token(
  end: List(String),
  taken: List(String),
) -> #(String, List(String)) {
  let #(quote, rest) = split(end, 1)
  #(concat(reverse(taken)) <> concat(quote), rest)
}

fn is_dot(c: String) -> Bool {
  c == "."
}

fn is_line_character(c: String) -> Bool {
  c != "\n"
}

fn parse_dots(
  characters: List(String),
  aliases: List(String),
  tokens: List(Token),
) -> List(Token) {
  let #(dots, rest) = split_while(characters, is_dot)
  let token = concat(dots)
  lex(rest, aliases, token == ".", [Code(token), ..tokens])
}
