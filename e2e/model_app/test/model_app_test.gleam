//// Runs the generated models against the database in
//// MODEL_APP_DATABASE_URL and prints one line for each check, each line
//// starting with `| `. The tests of dream_model compare the lines with
//// expected_output.txt.

import app/controllers/user_controller.{create}
import app/models/database_types.{
  type Mood, Address, Happy, InviteRoleOwner, Label1, Label100, Member,
  MembershipRoleOwner, Place, Sad, many_labels_from_string,
  many_labels_to_string, membership_role_to_string, mood_from_string,
  mood_to_string, odd_label_to_string,
}
import app/models/oddity
import app/models/post.{authors, by_user, publish, titles, total}
import app/models/sample.{
  amounts, echo_amount, echo_amounts, get, insert, set_typed, tags, typed,
}
import app/models/user.{
  count, created_at, delete, find, find_by_email, rename, search,
}
import app/startup.{check_models}
import dream/http/response.{type Response, Response}
import dream_errors.{type Error, kind_name}
import dream_postgres/client.{
  type Connection, type QueryError, And, Box, Circle, EmptyRange, Exclusive,
  Inclusive, Interval, IpNetwork, Ipv4, Ipv6, Lexeme, Line, LineSegment, Path,
  Point, Polygon, Range, Term, TimeWithOffset, Unbounded, WeightA, WeightB,
  execute, from_url, ip_network_to_string, json_from_string, json_to_string,
  mac_address_from_string, mac_address_to_string, query, violated_constraint,
}
import gleam/dict
import gleam/dynamic/decode
import gleam/int.{to_string}
import gleam/io.{println}
import gleam/list.{each, first}
import gleam/option.{type Option, None, Some}
import gleam/result.{map, map_error, unwrap}
import gleam/string.{inspect, split, split_once}
import gleam/time/calendar.{
  type Date, type TimeOfDay, Date, February, March, TimeOfDay, utc_offset,
}
import gleam/time/timestamp.{compare, from_calendar, from_unix_seconds}
import youid/uuid

@external(erlang, "model_app_ffi", "get_env")
fn get_env(name: String) -> Result(String, Nil)

pub fn main() -> Nil {
  let assert Ok(url) = get_env("MODEL_APP_DATABASE_URL")
  let assert Ok(db) = from_url(url)
  show("startup.check_models", check_models(db))
  check_users(db)
  show_response("user_controller.show", user_controller.show(db, 1))
  show_response(
    "user_controller.show of a missing user",
    user_controller.show(db, 99),
  )
  show_response(
    "user_controller.create of a taken email",
    create(db, "ann@example.com"),
  )
  check_posts(db)
  check_samples(db)
  check_typed(db)
  check_oddities(db)
  show_error("user.delete of a user with posts", delete(db, 1), user_cause)
  run(db, "alter table users add column age int")
  show(
    "startup.check_models after a new column",
    check_models(db) |> map_error(first_line),
  )
}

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

/// Shows the error of a model function as data: its kind, its message and
/// its cause, which `describe` gives as text. The details of the error of
/// the database can differ between PostgreSQL versions, so only its
/// constructor shows, and the name of the constraint of a
/// `ConstraintViolated`, from `violated_constraint`.
fn show_error(
  label: String,
  value: Result(a, Error(cause)),
  describe: fn(cause) -> String,
) -> Nil {
  let text = case value {
    Ok(found) -> "Ok " <> inspect(found)
    Error(error) ->
      kind_name(error)
      <> " "
      <> dream_errors.message(error)
      <> cause_text(dream_errors.cause(error), describe)
  }
  println("| " <> label <> ": " <> text)
}

fn cause_text(cause: Option(cause), describe: fn(cause) -> String) -> String {
  case cause {
    None -> ""
    Some(cause) -> " (cause: " <> describe(cause) <> ")"
  }
}

/// A hinted constraint shows as its constructor before the error of the
/// database. The match names each constructor of `UserConstraint`, so a
/// new hint does not compile until the app handles it.
fn user_cause(cause: user.UserCause) -> String {
  case cause {
    user.Violated(constraint: user.UsersEmailKey, error:) ->
      "Violated UsersEmailKey, " <> query_cause(error)
    user.Query(error:) -> query_cause(error)
  }
}

fn sample_cause(cause: sample.SampleCause) -> String {
  case cause {
    sample.Violated(constraint: sample.SamplesLabelIndex, error:) ->
      "Violated SamplesLabelIndex, " <> query_cause(error)
    sample.Query(error:) -> query_cause(error)
  }
}

/// The model post hints no constraint, so its cause has one constructor.
fn post_cause(cause: post.PostCause) -> String {
  let post.Query(error:) = cause
  query_cause(error)
}

fn oddity_cause(cause: oddity.OddityCause) -> String {
  let oddity.Query(error:) = cause
  query_cause(error)
}

fn query_cause(cause: QueryError) -> String {
  case violated_constraint(cause) {
    Ok(constraint) -> cause_kind(cause) <> " of " <> constraint
    Error(Nil) -> cause_kind(cause)
  }
}

fn cause_kind(cause: QueryError) -> String {
  let text = inspect(cause)
  case split_once(text, "(") {
    Ok(#(kind, _)) -> kind
    Error(Nil) -> text
  }
}

fn check_users(db: Connection) -> Nil {
  show("user.create", user.create(db, "ann@example.com", Some("Ann")))
  show_error(
    "user.create of a taken email",
    user.create(db, "ANN@example.com", None),
    user_cause,
  )
  show(
    "user.create without a nickname",
    user.create(db, "bob@example.com", None),
  )
  show("user.find", find(db, 1))
  show_error("user.find of a missing user", find(db, 99), user_cause)
  show("user.count", count(db))
  show("user.find_by_email", find_by_email(db, "BOB@example.com"))
  show("user.find_by_email of no user", find_by_email(db, "nobody"))
  show("user.list", user.list(db))
  show("user.search", search(db, "%example.com", None))
  show("user.search with a nickname", search(db, "%", Some("Ann")))
  show("user.rename", rename(db, 3, Some("Bobby")))
  show("user.find after rename", find(db, 3))
  show("user.rename to NULL", rename(db, 3, None))
  show("user.find after rename to NULL", find(db, 3))
  show(
    "user.created_at is a time after 2020",
    created_at(db, 1)
      |> map(fn(created) { compare(created, from_unix_seconds(1_577_836_800)) }),
  )
  show("user.delete", delete(db, 3))
  show_error("user.find after delete", find(db, 3), user_cause)
}

fn check_posts(db: Connection) -> Nil {
  show("post.create", post.create(db, 1, "Hello", None))
  show("post.publish", publish(db, 1))
  show("post.publish of a missing post", publish(db, 99))
  show("post.authors", authors(db, True))
  show("post.by_user", by_user(db, 1))
  show("post.titles", titles(db))
  show("post.total", total(db, 1))
  show_error("post.total of a user with no posts", total(db, 2), post_cause)
}

/// Stores infinity in a row, and shows the error of sample.get for each
/// time column that holds it.
fn check_infinity(db: Connection) -> Nil {
  run(db, "update samples set happened_at = 'infinity' where id = 1")
  show_error("sample.get of an infinite timestamp", get(db, 1), sample_cause)
  run(
    db,
    "update samples set happened_at = null, happened_at_zone = '-infinity' where id = 1",
  )
  show_error("sample.get of an infinite timestamptz", get(db, 1), sample_cause)
  run(
    db,
    "update samples set happened_at_zone = null, day = 'infinity' where id = 1",
  )
  show_error("sample.get of an infinite date", get(db, 1), sample_cause)
  run(db, "update samples set day = null where id = 1")
}

/// Sends each numeric text to PostgreSQL and reads it back: the text must
/// come back exactly, with its scale and its trailing zeros.
fn check_numeric(db: Connection) -> Nil {
  [
    "1.50", "123456789012345678901234567890.123456789012345678901234567890",
    "0.000000000000000000000000000000000000000000000000001", "-42.10", "NaN",
    "Infinity", "-Infinity",
  ]
  |> each(fn(text) {
    show(
      "sample.echo_amount of " <> text,
      echo_amount(db, text)
        |> map(fn(exact) { #(exact, exact == text) }),
    )
  })
  show_error(
    "sample.echo_amount of text that is not a number",
    echo_amount(db, "12,50"),
    sample_cause,
  )
  show("sample.amounts of a text array", amounts(db, ["1.50", "-0.001"]))
  show(
    "sample.echo_amounts of a numeric array",
    echo_amounts(db, ["1.50", "123456789012345678901234567890.000001", "NaN"]),
  )
  run(db, "update samples set amount = 99999999999999999999.99 where id = 1")
  show(
    "sample.get of a large amount",
    get(db, 1) |> map(fn(found) { found.amount }),
  )
}

/// Reads the tags of row 1 with the promise that no element is NULL: first
/// with a NULL element, then with none, then with no array.
fn check_element_promise(db: Connection) -> Nil {
  show_error("sample.tags with a NULL element", tags(db, 1), sample_cause)
  run(db, "update samples set tags = '{a,b}' where id = 1")
  show("sample.tags with no NULL element", tags(db, 1))
  run(db, "update samples set tags = null where id = 1")
  show("sample.tags of a NULL array", tags(db, 1))
}

fn run(db: Connection, sql: String) -> Nil {
  let assert Ok(_) =
    sql
    |> query
    |> execute(db)
  Nil
}

fn check_samples(db: Connection) -> Nil {
  let happened_at =
    from_calendar(
      Date(2024, February, 29),
      TimeOfDay(13, 14, 15, 0),
      utc_offset,
    )
  let inserted =
    insert(
      db,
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
      json_from_string("{\"a\": 1}") |> option.from_result,
      json_from_string("{\"b\": [1, 2]}") |> option.from_result,
      Some(Happy),
      Some(True),
      Some(<<1, 2, 3>>),
      uuid.from_string("018f2c4e-7b3a-7c2d-9e4f-0123456789ab")
        |> option.from_result,
      Some(happened_at),
      Some(happened_at),
      Some(Date(2024, February, 29)),
      Some(TimeOfDay(13, 14, 15, 0)),
      Some([Some("a"), None]),
      Some([1, 2]),
      5,
    )
  show("sample.insert", inserted)
  show("sample.get", get(db, 1))
  show(
    "timestamp round trip",
    get(db, 1)
      |> map(fn(found) { found.happened_at == Some(happened_at) }),
  )
  show(
    "json and uuid round trip",
    get(db, 1)
      |> map(fn(found) {
        #(
          option.map(found.binary_document, json_to_string),
          option.map(found.identifier, uuid.to_string),
        )
      }),
  )
  show(
    "array with a NULL element round trip",
    get(db, 1)
      |> map(fn(found) { found.tags == Some([Some("a"), None]) }),
  )
  check_infinity(db)
  check_numeric(db)
  check_element_promise(db)
  show_error(
    "sample.insert of a taken label",
    insert(
      db,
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
    ),
    sample_cause,
  )
}

/// Writes a value of each type of the typed columns into row 1 and reads
/// them back.
fn check_typed(db: Connection) -> Nil {
  let happened_at =
    from_calendar(
      Date(2024, February, 29),
      TimeOfDay(13, 14, 15, 0),
      utc_offset,
    )
  let assert Ok(mac) = mac_address_from_string("08:00:2b:01:02:03")
  let assert Ok(mac8) = mac_address_from_string("08:00:2b:01:02:03:04:05")
  show(
    "sample.set_typed",
    set_typed(
      db,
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
        Lexeme("rat", [#(2, WeightB), #(5, client.WeightD)]),
      ]),
      Some(And(Term("fat", [], False), Term("rat", [WeightA], True))),
      Some(TimeWithOffset(TimeOfDay(13, 14, 15, 0), 3600)),
      Some(<<5:3>>),
      Some(<<1:1, 0:1, 1:1, 1:1>>),
      Some(#(3, 7)),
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
    ),
  )
  show("sample.typed", typed(db, 1))
  show(
    "the server text of the typed columns",
    text_of(
      db,
      "select concat_ws(' ', address, network, mac, mac8, search, question, during, big_during, amount_range, days, home, place, ranges) from samples where id = 1",
    ),
  )
  show(
    "inet, cidr and mac texts",
    typed(db, 1)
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
      db,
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
    ),
    sample_cause,
  )
  run(db, "alter type mood add value 'angry'")
  run(db, "update samples set feeling = 'angry' where id = 1")
  show_error(
    "sample.get of a label that the type does not know",
    get(db, 1),
    sample_cause,
  )
  run(
    db,
    "update samples set feeling = 'sad', location = point('NaN', 1) where id = 1",
  )
  show_error("sample.typed of a point with NaN", typed(db, 1), sample_cause)
  run(db, "update samples set location = null where id = 1")
}

/// The functions of a generated enum.
fn check_enums() -> Nil {
  show("mood_to_string", mood_to_string(Sad))
  show("mood_from_string of a label", mood_from_string("happy"))
  show("mood_from_string of another text", mood_from_string("Happy"))
  show(
    "membership_role_to_string of the prefixed constructor",
    membership_role_to_string(MembershipRoleOwner),
  )
  let moods: List(Mood) = [Happy, Sad]
  show("each mood", moods)
}

fn text_of(db: Connection, sql: String) -> Result(String, QueryError) {
  sql
  |> query
  |> client.returning(decode.at([0], decode.string))
  |> execute(db)
  |> map(fn(returned) { first(returned.rows) |> unwrap("") })
}

/// Odd values of each new type on real data: odd labels, an enum with 100
/// labels, domains, NULL fields, edges of each range of values, and a round
/// trip of each edge value through a parameter.
fn check_oddities(db: Connection) -> Nil {
  let assert Ok(labels) = oddity.many_labels(db)
  show("oddity.many_labels count", list.length(labels))
  show("oddity.many_labels first and last", #(first(labels), list.last(labels)))
  show(
    "each of the 100 labels round trip",
    list.all(labels, fn(label) {
      many_labels_from_string(many_labels_to_string(label)) == Ok(label)
    }),
  )
  show("many_labels_to_string of Label1 and Label100", #(
    many_labels_to_string(Label1),
    many_labels_to_string(Label100),
  ))
  let assert Ok(odd_labels) = oddity.odd_labels(db)
  show("oddity.odd_labels", odd_labels)
  show("the text of each odd label", list.map(odd_labels, odd_label_to_string))
  show(
    "each odd label through a parameter",
    list.map(odd_labels, fn(label) { oddity.echo_odd(db, label) == Ok(label) }),
  )
  show("oddity.composites", oddity.composites(db))
  show_error("oddity.infinite_days", oddity.infinite_days(db), oddity_cause)
  show_error(
    "oddity.infinite_periods",
    oddity.infinite_periods(db),
    oddity_cause,
  )
  let assert Ok(edges) = oddity.edges(db)
  show("oddity.edges", edges)
  show(
    "each edge through a parameter",
    oddity.echo_edges(
      db,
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
    )
      == Ok(edges),
  )
  show(
    "oddity.insert",
    oddity.insert(
      db,
      Some(database_types.WithSpace),
      Some([Some(database_types.Type), None]),
      Some(Label100),
      Some(Sad),
      Interval(months: 0, days: 1, microseconds: -1),
      Range(Inclusive(1), Exclusive(999)),
      Some(IpNetwork(Ipv4(192, 168, 0, 0), 16)),
      Some(dict.from_list([#("k", Some("v")), #("", Some(""))])),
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
    ),
  )
  show("oddity.get", oddity.get(db, 1))
  show("oddity.null_value_pairs", oddity.null_value_pairs(db))
  show_error(
    "oddity.insert of an hstore value that is NULL",
    oddity.insert(
      db,
      None,
      None,
      None,
      None,
      Interval(months: 0, days: 0, microseconds: 0),
      Range(Inclusive(1), Exclusive(2)),
      None,
      Some(dict.from_list([#("none", None)])),
      None,
      None,
      None,
      None,
      None,
      None,
    ),
    oddity_cause,
  )
  show_error(
    "oddity.insert of a span that its domain refuses",
    oddity.insert(
      db,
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
    ),
    oddity_cause,
  )
}
