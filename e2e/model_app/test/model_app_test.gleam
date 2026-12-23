//// Runs the generated models against the database in
//// MODEL_APP_DATABASE_URL and prints one line for each check, each line
//// starting with `| `. The tests of dream_model compare the lines with
//// expected_output.txt.

import app/controllers/user_controller.{create}
import app/controllers/user_controller_test.{validate_user_controller}
import app/models/clash_test.{validate_clash}
import app/models/database_types.{
  type Mood, Address, Happy, InviteRoleOwner, Label1, Label100, Member, Place,
  Sad, Type, WithSpace,
}
import app/models/database_types_test.{validate_database_types}
import app/models/oddity.{
  composites, get_edges, get_infinite_days, get_infinite_periods,
  get_null_value_pairs, get_odd, load_labels,
}
import app/models/oddity_test.{validate_oddity}
import app/models/post.{authors, find_by_user, publish, titles, total}
import app/models/post_test.{validate_post}
import app/models/sample.{
  SamplesLabelIndex, amounts, get, get_amount, get_amounts, insert, set_typed,
  tags, typed,
}
import app/models/sample_test.{validate_sample}
import app/models/user.{
  UsersEmailKey, count, delete, find, find_by_email, get_created_at, rename,
  search,
}
import app/models/user_test.{validate_user}
import app/startup.{validate_models}
import app/startup_test.{validate_startup}
import dream/http/response.{type Response}
import dream_errors.{type Error, get_kind_name, get_message}
import dream_postgres/codec.{text}
import dream_postgres/error.{type PostgresError, get_constraint_name}
import dream_postgres/geometry.{
  Box, Circle, Line, LineSegment, Path, Point, Polygon,
}
import dream_postgres/json.{json_to_string, parse_json}
import dream_postgres/network.{
  IpNetwork, Ipv4, Ipv6, ip_network_to_string, mac_address_to_string,
  parse_mac_address,
}
import dream_postgres/pool.{type Connection, start_pool}
import dream_postgres/query.{one, query, run_sql}
import dream_postgres/range.{EmptyRange, Exclusive, Inclusive, Range, Unbounded}
import dream_postgres/row.{single}
import dream_postgres/text_search.{And, Lexeme, Term, WeightA, WeightB, WeightD}
import dream_postgres/tid.{Tid}
import dream_postgres/time.{Interval, TimeWithOffset}
import dream_postgres/url.{parse_database_url}
import dream_uuid.{from_string}
import gleam/dict.{from_list}
import gleam/int.{to_string}
import gleam/io.{println}
import gleam/list.{each, first, last, length}
import gleam/option.{None, Some, from_result}
import gleam/result.{map, map_error, unwrap}
import gleam/string.{inspect, split}
import gleam/time/calendar.{Date, February, March, TimeOfDay, utc_offset}
import gleam/time/timestamp.{compare, from_calendar, from_unix_seconds}

pub fn main() -> Nil {
  let assert Ok(url) = get_env("MODEL_APP_DATABASE_URL")
  let assert Ok(config) = parse_database_url(url)
  let assert Ok(connection) = start_pool(config)
  validate_user_controller(connection)
  validate_clash(connection)
  validate_post(connection)
  validate_sample(connection)
  validate_user(connection)
  validate_oddity(connection)
  validate_database_types(connection)
  validate_startup(connection)
  show("startup.validate_models", validate_models(connection))
  check_users(connection)
  show_response("user_controller.show", user_controller.show(1, connection))
  show_response(
    "user_controller.show of a missing user",
    user_controller.show(99, connection),
  )
  show_response(
    "user_controller.create of a taken email",
    create("ann@example.com", connection),
  )
  check_posts(connection)
  check_samples(connection)
  check_typed(connection)
  check_oddities(connection)
  show_error(
    "user.delete of a user with posts",
    delete(1, connection),
    user_violated,
  )
  run("alter table users add column age int", connection)
  show(
    "startup.validate_models after a new column",
    validate_models(connection) |> map_error(list.map(_, first_line)),
  )
}

@external(erlang, "model_app_ffi", "get_env")
fn get_env(name: String) -> Result(String, Nil)

/// The first line of a message. The other lines hold fingerprints, which
/// are different on each PostgreSQL version.
fn first_line(message: String) -> String {
  split(message, "\n") |> first |> unwrap(message)
}

fn show(label: String, value: a) -> Nil {
  println("| " <> label <> ": " <> inspect(value))
}

fn show_response(label: String, found: Response) -> Nil {
  println(
    "| "
    <> label
    <> ": "
    <> to_string(found.status)
    <> " "
    <> inspect(found.body),
  )
}

/// Shows the error of a model function as data: its kind, its message,
/// the constraint that it names, and the hinted constraint that `violated`
/// of the model gives, as `describe` writes it.
fn show_error(
  label: String,
  value: Result(a, Error(PostgresError)),
  describe: fn(Error(PostgresError)) -> String,
) -> Nil {
  let text = case value {
    Ok(found) -> "Ok " <> inspect(found)
    Error(error) ->
      get_kind_name(error)
      <> " "
      <> get_message(error)
      <> " (constraint: "
      <> inspect(get_constraint_name(error))
      <> ", violated: "
      <> describe(error)
      <> ")"
  }
  println("| " <> label <> ": " <> text)
}

/// The hinted constraint of an error of the model user. The match names
/// each constructor of `UserConstraint`, so a new hint does not compile
/// until the app handles it.
fn user_violated(error: Error(PostgresError)) -> String {
  case user.violated(error) {
    Some(UsersEmailKey) -> "UsersEmailKey"
    None -> "no hinted constraint"
  }
}

fn sample_violated(error: Error(PostgresError)) -> String {
  case sample.violated(error) {
    Some(SamplesLabelIndex) -> "SamplesLabelIndex"
    None -> "no hinted constraint"
  }
}

/// The models post and oddity hint no constraint, so they have no
/// `violated` function.
fn no_hints(_error: Error(PostgresError)) -> String {
  "the model has no hints"
}

fn check_users(connection: Connection) -> Nil {
  show("user.create", user.create("ann@example.com", Some("Ann"), connection))
  show_error(
    "user.create of a taken email",
    user.create("ANN@example.com", None, connection),
    user_violated,
  )
  show(
    "user.create without a nickname",
    user.create("bob@example.com", None, connection),
  )
  show("user.find", find(1, connection))
  show_error("user.find of a missing user", find(99, connection), user_violated)
  show("user.count", count(connection))
  show("user.find_by_email", find_by_email("BOB@example.com", connection))
  show("user.find_by_email of no user", find_by_email("nobody", connection))
  show("user.list", user.list(connection))
  show("user.search", search("%example.com", None, connection))
  show("user.search with a nickname", search("%", Some("Ann"), connection))
  show("user.rename", rename(3, Some("Bobby"), connection))
  show("user.find after rename", find(3, connection))
  show("user.rename to NULL", rename(3, None, connection))
  show("user.find after rename to NULL", find(3, connection))
  show(
    "user.get_created_at is a time after 2020",
    get_created_at(1, connection)
      |> map(fn(created) { compare(created, from_unix_seconds(1_577_836_800)) }),
  )
  show("user.delete", delete(3, connection))
  show_error("user.find after delete", find(3, connection), user_violated)
}

fn check_posts(connection: Connection) -> Nil {
  show("post.create", post.create(1, "Hello", None, connection))
  show("post.publish", publish(1, connection))
  show("post.publish of a missing post", publish(99, connection))
  show("post.authors", authors(True, connection))
  show("post.find_by_user", find_by_user(1, connection))
  show("post.titles", titles(connection))
  show("post.total", total(1, connection))
  show_error(
    "post.total of a user with no posts",
    total(2, connection),
    no_hints,
  )
}

/// Stores infinity in a row, and shows the error of sample.get for each
/// time column that holds it.
fn check_infinity(connection: Connection) -> Nil {
  run("update samples set happened_at = 'infinity' where id = 1", connection)
  show_error(
    "sample.get of an infinite timestamp",
    get(1, connection),
    sample_violated,
  )
  run(
    "update samples set happened_at = null, happened_at_zone = '-infinity' where id = 1",
    connection,
  )
  show_error(
    "sample.get of an infinite timestamptz",
    get(1, connection),
    sample_violated,
  )
  run(
    "update samples set happened_at_zone = null, day = 'infinity' where id = 1",
    connection,
  )
  show_error(
    "sample.get of an infinite date",
    get(1, connection),
    sample_violated,
  )
  run("update samples set day = null where id = 1", connection)
}

/// Sends each numeric text to PostgreSQL and reads it back: the text must
/// come back exactly, with its scale and its trailing zeros.
fn check_numeric(connection: Connection) -> Nil {
  [
    "1.50", "123456789012345678901234567890.123456789012345678901234567890",
    "0.000000000000000000000000000000000000000000000000001", "-42.10", "NaN",
    "Infinity", "-Infinity",
  ]
  |> each(fn(text) {
    show(
      "sample.get_amount of " <> text,
      get_amount(text, connection)
        |> map(fn(exact) { #(exact, exact == text) }),
    )
  })
  show_error(
    "sample.get_amount of text that is not a number",
    get_amount("12,50", connection),
    sample_violated,
  )
  show(
    "sample.amounts of a text array",
    amounts(["1.50", "-0.001"], connection),
  )
  show(
    "sample.get_amounts of a numeric array",
    get_amounts(
      ["1.50", "123456789012345678901234567890.000001", "NaN"],
      connection,
    ),
  )
  run(
    "update samples set amount = 99999999999999999999.99 where id = 1",
    connection,
  )
  show(
    "sample.get of a large amount",
    get(1, connection) |> map(fn(found) { found.amount }),
  )
}

/// Reads the tags of row 1 with the promise that no element is NULL: first
/// with a NULL element, then with none, then with no array.
fn check_element_promise(connection: Connection) -> Nil {
  show_error(
    "sample.tags with a NULL element",
    tags(1, connection),
    sample_violated,
  )
  run("update samples set tags = '{a,b}' where id = 1", connection)
  show("sample.tags with no NULL element", tags(1, connection))
  run("update samples set tags = null where id = 1", connection)
  show("sample.tags of a NULL array", tags(1, connection))
}

fn run(sql: String, connection: Connection) -> Nil {
  let assert Ok(Nil) = run_sql(sql, connection)
  Nil
}

fn check_samples(connection: Connection) -> Nil {
  let happened_at =
    from_calendar(
      Date(2024, February, 29),
      TimeOfDay(13, 14, 15, 0),
      utc_offset,
    )
  let inserted =
    insert(
      Some(7),
      Some(9_000_000_000),
      Some(42),
      Some(1.5),
      Some(2.25),
      Some("12.50"),
      Some("first"),
      Some("abc"),
      Some("short"),
      Some("Mixed"),
      parse_json("{\"a\": 1}") |> from_result,
      parse_json("{\"b\": [1, 2]}") |> from_result,
      Some(Happy),
      Some(True),
      Some(<<1, 2, 3>>),
      from_string("018f2c4e-7b3a-7c2d-9e4f-0123456789ab")
        |> from_result,
      Some(happened_at),
      Some(happened_at),
      Some(Date(2024, February, 29)),
      Some(TimeOfDay(13, 14, 15, 0)),
      Some([Some("a"), None]),
      Some([1, 2]),
      5,
      connection,
    )
  show("sample.insert", inserted)
  show("sample.get", get(1, connection))
  show(
    "timestamp round trip",
    get(1, connection)
      |> map(fn(found) { found.happened_at == Some(happened_at) }),
  )
  show(
    "json and uuid round trip",
    get(1, connection)
      |> map(fn(found) {
        #(
          option.map(found.binary_document, json_to_string),
          option.map(found.identifier, dream_uuid.to_string),
        )
      }),
  )
  show(
    "array with a NULL element round trip",
    get(1, connection)
      |> map(fn(found) { found.tags == Some([Some("a"), None]) }),
  )
  check_infinity(connection)
  check_numeric(connection)
  check_element_promise(connection)
  show_error(
    "sample.insert of a taken label",
    insert(
      None,
      None,
      None,
      None,
      None,
      None,
      Some("first"),
      Some("xyz"),
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      1,
      connection,
    ),
    sample_violated,
  )
}

/// Writes a value of each type of the typed columns into row 1 and reads
/// them back.
fn check_typed(connection: Connection) -> Nil {
  let happened_at =
    from_calendar(
      Date(2024, February, 29),
      TimeOfDay(13, 14, 15, 0),
      utc_offset,
    )
  let assert Ok(mac) = parse_mac_address("08:00:2b:01:02:03")
  let assert Ok(mac8) = parse_mac_address("08:00:2b:01:02:03:04:05")
  show(
    "sample.set_typed",
    set_typed(
      1,
      Some(Interval(months: 14, days: 3, microseconds: 4_000_005)),
      Some(IpNetwork(Ipv4(203, 0, 113, 9), 32)),
      Some(IpNetwork(Ipv6(8193, 3512, 0, 0, 0, 0, 0, 0), 32)),
      Some(mac),
      Some(mac8),
      Some(Point(1.5, -2.0)),
      Some(Line(1.0, -1.0, 0.5)),
      Some(LineSegment(Point(0.0, 0.0), Point(1.0, 1.0))),
      Some(Box(Point(2.0, 2.0), Point(0.0, 0.0))),
      Some(Path(open: True, points: [Point(0.0, 0.0), Point(1.0, 2.0)])),
      Some(Polygon([Point(0.0, 0.0), Point(1.0, 0.0), Point(0.0, 1.0)])),
      Some(Circle(Point(0.0, 0.0), 2.5)),
      Some([
        Lexeme("fat", [#(1, WeightA)]),
        Lexeme("rat", [#(2, WeightB), #(5, WeightD)]),
      ]),
      Some(And(Term("fat", [], False), Term("rat", [WeightA], True))),
      Some(TimeWithOffset(TimeOfDay(13, 14, 15, 0), 3600)),
      Some(<<5:3>>),
      Some(<<1:1, 0:1, 1:1, 1:1>>),
      Some(Tid(3, 7)),
      Some(12_345),
      Some(16_777_216),
      Some(42),
      Some("<a>b</a>"),
      Some("$.a[*]"),
      Some("x"),
      Some("top.science.astronomy"),
      Some("*.science.*"),
      Some("astronomy & !biology"),
      Some(Range(Inclusive(1), Exclusive(5))),
      Some(Range(Unbounded, Inclusive(9_000_000_000))),
      Some(Range(Inclusive("1.50"), Exclusive("2.250"))),
      Some(Range(
        Inclusive(Date(2024, February, 1)),
        Exclusive(Date(2024, March, 1)),
      )),
      Some(Range(Inclusive(happened_at), Unbounded)),
      Some(EmptyRange),
      Some(Range(Exclusive(0.5), Inclusive(1.5))),
      Some([Some(Happy), None, Some(Sad)]),
      Some(InviteRoleOwner),
      Some(Member),
      Some([Range(Inclusive(1), Inclusive(3)), EmptyRange]),
      Some(Address(Some("Main St"), Some("Springfield"), None)),
      Some(Place(
        Some("cafe"),
        Some(Address(Some("Elm"), None, Some("12345"))),
        Some(Happy),
        Some([Some("a"), None]),
        Some(Point(1.0, 2.0)),
        Some("1.50"),
      )),
      connection,
    ),
  )
  show("sample.typed", typed(1, connection))
  show(
    "the server text of the typed columns",
    text_of(
      "select concat_ws(' ', address, network, mac, mac8, search, question, during, big_during, amount_range, days, home, place, ranges) from samples where id = 1",
      connection,
    ),
  )
  show(
    "inet, cidr and mac texts",
    typed(1, connection)
      |> map(fn(found) {
        #(
          option.map(found.address, ip_network_to_string),
          option.map(found.network, ip_network_to_string),
          option.map(found.mac8, mac_address_to_string),
        )
      }),
  )
  check_enums()
  show_error(
    "sample.set_typed of a cidr with host bits",
    set_typed(
      1,
      None,
      None,
      Some(IpNetwork(Ipv4(10, 0, 0, 1), 8)),
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      connection,
    ),
    sample_violated,
  )
  run("update samples set location = point('NaN', 1) where id = 1", connection)
  show_error(
    "sample.typed of a point with NaN",
    typed(1, connection),
    sample_violated,
  )
  run("update samples set location = null where id = 1", connection)
  run("alter type mood add value 'angry'", connection)
  run("update samples set feeling = 'angry' where id = 1", connection)
  show_error(
    "sample.get of a label that the type does not know",
    get(1, connection),
    sample_violated,
  )
  run("update samples set feeling = 'sad' where id = 1", connection)
}

/// The constructors of a generated enum.
fn check_enums() -> Nil {
  let moods: List(Mood) = [Happy, Sad]
  show("each mood", moods)
}

fn text_of(
  sql: String,
  connection: Connection,
) -> Result(String, Error(PostgresError)) {
  query(sql)
  |> one(single(text), connection)
}

/// Odd values of each new type on real data: odd labels, an enum with 100
/// labels, domains, NULL fields, edges of each range of values, and a round
/// trip of each edge value through a parameter.
fn check_oddities(connection: Connection) -> Nil {
  let assert Ok(labels) = load_labels(connection)
  show("oddity.load_labels count", length(labels))
  show("oddity.load_labels first and last", #(first(labels), last(labels)))
  show("the first and the last of the 100 labels", #(
    first(labels) == Ok(Label1),
    last(labels) == Ok(Label100),
  ))
  let assert Ok(load_odd_labels) = oddity.load_odd_labels(connection)
  show("oddity.load_odd_labels", load_odd_labels)
  show(
    "each odd label through a parameter",
    list.map(load_odd_labels, fn(label) {
      get_odd(label, connection) == Ok(label)
    }),
  )
  show("oddity.composites", composites(connection))
  show_error(
    "oddity.get_infinite_days",
    get_infinite_days(connection),
    no_hints,
  )
  show_error(
    "oddity.get_infinite_periods",
    get_infinite_periods(connection),
    no_hints,
  )
  let assert Ok(edges) = oddity.edges(connection)
  show("oddity.edges", edges)
  show(
    "each edge through a parameter",
    get_edges(
      edges.nil_uuid,
      edges.max_uuid,
      edges.document,
      edges.raw_document,
      edges.everything,
      edges.up_to_five,
      edges.nothing,
      edges.point_range,
      edges.longest,
      edges.mixed,
      edges.all_v4,
      edges.all_v6,
      edges.last_v6,
      edges.mapped,
      edges.no_words,
      edges.last_word,
      edges.deep_query,
      edges.no_bits,
      edges.one_bit,
      edges.long_bits,
      edges.least_money,
      edges.first_row,
      edges.no_lsn,
      edges.last_lsn,
      edges.last_xid,
      edges.far_point,
      edges.empty_circle,
      edges.one_point,
      edges.open_path,
      edges.offset_time,
      edges.pairs,
      edges.empty_pairs,
      edges.no_spans,
      edges.spans,
      edges.amounts,
      edges.odd,
      edges.odds,
      edges.name_text,
      edges.tree,
      connection,
    )
      == Ok(edges),
  )
  show(
    "oddity.insert",
    oddity.insert(
      Some(WithSpace),
      Some([Some(Type), None]),
      Some(Label100),
      Some(Sad),
      Interval(months: 0, days: 1, microseconds: -1),
      Range(Inclusive(1), Exclusive(999)),
      Some(IpNetwork(Ipv4(192, 168, 0, 0), 16)),
      Some(from_list([#("k", Some("v")), #("", Some(""))])),
      Some([Range(Inclusive(1), Exclusive(3)), Range(Inclusive(7), Unbounded)]),
      Some([Range(Exclusive("0.10"), Inclusive("0.20"))]),
      Some([EmptyRange]),
      Some([Range(Inclusive(-1.5), Exclusive(1.5))]),
      Some(Address(Some("1 Main"), None, Some("z"))),
      Some([
        Place(
          Some("park"),
          Some(Address(None, Some("Elm"), None)),
          None,
          Some([None, Some("b")]),
          None,
          Some("0.5"),
        ),
        Place(None, None, Some(Sad), None, None, None),
      ]),
      connection,
    ),
  )
  show("oddity.get", oddity.get(1, connection))
  show("oddity.get_null_value_pairs", get_null_value_pairs(connection))
  show_error(
    "oddity.insert of an hstore value that is NULL",
    oddity.insert(
      None,
      None,
      None,
      None,
      Interval(months: 0, days: 0, microseconds: 0),
      Range(Inclusive(1), Exclusive(2)),
      None,
      Some(from_list([#("none", None)])),
      None,
      None,
      None,
      None,
      None,
      None,
      connection,
    ),
    no_hints,
  )
  show_error(
    "oddity.insert of a span that its domain refuses",
    oddity.insert(
      None,
      None,
      None,
      None,
      Interval(months: 12, days: 0, microseconds: 0),
      Range(Inclusive(1), Exclusive(2)),
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      None,
      connection,
    ),
    no_hints,
  )
}
