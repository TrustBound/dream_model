//// Tests for `dream_model/generator/gleam_type`, on the generator database.

import dream_model/generator/gleam_type.{
  type GleamType, type Refusal, AnonymousRecord, BadField, BadLabel, BadTypeName,
  BitArrayType, BoolType, ClientType, CompositeDefinition, CompositeType,
  DateType, EnumDefinition, EnumType, FloatType, GeneratedEnum, GeneratedRecord,
  InField, IntType, IntervalType, ListType, MultirangeType, NoLabels,
  NumericType, RangeType, SameField, SameVariant, StringType, TimeOfDayType,
  TimestampType, TimestampWithTimeZoneType, Unsupported, decoder_text,
  definitions, empty_types, encode_call, encoder_text, fingerprint_types,
  function_base, has_numeric, label_variant, load, local_decoder_text,
  local_encoder_text, local_type_text, parameter_type_text, promised_list_text,
  refusal_text, resolve, type_text,
}
import dream_model/nullability.{close, connect, execute}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/model_database.{url}
import gleam/int.{parse}
import gleam/list.{append, map}
import gleam/option.{Some}
import gleam/string.{inspect}

pub fn tests(version: Int) -> TestSuite {
  describe("dream_model/generator/gleam_type", [
    resolve_tests(version),
    text_tests(),
    refusal_tests(),
  ])
}

/// Resolves the type that a SQL type name names, as `regtype` reads it.
fn resolve_named(
  version: Int,
  type_name: String,
) -> Result(GleamType, Refusal) {
  resolve_found(version, "select $1::text::regtype::oid::text", type_name)
}

/// Resolves the type whose oid a query gives.
fn resolve_found(
  version: Int,
  sql: String,
  parameter: String,
) -> Result(GleamType, Refusal) {
  let assert Ok(analyzer) = connect(url(version))
  let assert Ok([[Some(oid)]]) = execute(analyzer, sql, [Some(parameter)])
  let assert Ok(oid) = parse(oid)
  let assert Ok(types) = load(analyzer, [oid])
  let _ = close(analyzer)
  resolve(types, oid)
}

/// The types of the fingerprint of the types that the SQL type names name.
fn fingerprint_named(version: Int, type_names: List(String)) -> List(String) {
  let assert Ok(analyzer) = connect(url(version))
  let oids =
    map(type_names, fn(type_name) {
      let assert Ok([[Some(oid)]]) =
        execute(analyzer, "select $1::text::regtype::oid::text", [
          Some(type_name),
        ])
      let assert Ok(oid) = parse(oid)
      oid
    })
  let assert Ok(types) = load(analyzer, oids)
  let _ = close(analyzer)
  fingerprint_types(types, oids)
}

const hstore = ClientType("dict.Dict(String, Option(String))", "hstore")

const mood_definition = EnumDefinition("mood", "Mood", ["happy", "sad"])

const mood = EnumType(mood_definition)

const address_definition =
  CompositeDefinition(
    "address",
    "Address",
    "public.address",
    [#("street", StringType), #("city", StringType), #("zip", StringType)],
  )

const address = CompositeType(address_definition)

const place_definition =
  CompositeDefinition(
    "place",
    "Place",
    "public.place",
    [
      #("name", StringType),
      #("home", address),
      #("feeling", mood),
      #("tags", ListType(StringType)),
      #("spot", ClientType("client.Point", "point")),
      #("amount", NumericType),
    ],
  )

const place = CompositeType(place_definition)

fn resolve_tests(version: Int) {
  let cases = [
    #("smallint", Ok(IntType)),
    #("integer", Ok(IntType)),
    #("bigint", Ok(IntType)),
    #("oid", Ok(IntType)),
    #("money", Ok(IntType)),
    #("pg_lsn", Ok(IntType)),
    #("xid8", Ok(IntType)),
    #("real", Ok(FloatType)),
    #("double precision", Ok(FloatType)),
    #("numeric", Ok(NumericType)),
    #("text", Ok(StringType)),
    #("varchar", Ok(StringType)),
    #("char", Ok(StringType)),
    #("\"char\"", Ok(StringType)),
    #("name", Ok(StringType)),
    #("xml", Ok(StringType)),
    #("jsonpath", Ok(StringType)),
    #("citext", Ok(StringType)),
    #("ltree", Ok(StringType)),
    #("lquery", Ok(StringType)),
    #("ltxtquery", Ok(StringType)),
    #("json", Ok(ClientType("client.Json", "json"))),
    #("jsonb", Ok(ClientType("client.Json", "json"))),
    #("uuid", Ok(ClientType("client.Uuid", "uuid"))),
    #("inet", Ok(ClientType("client.IpNetwork", "ip_network"))),
    #("cidr", Ok(ClientType("client.IpNetwork", "ip_network"))),
    #("macaddr", Ok(ClientType("client.MacAddress", "mac_address"))),
    #("macaddr8", Ok(ClientType("client.MacAddress", "mac_address"))),
    #("point", Ok(ClientType("client.Point", "point"))),
    #("line", Ok(ClientType("client.Line", "line"))),
    #("lseg", Ok(ClientType("client.LineSegment", "line_segment"))),
    #("box", Ok(ClientType("client.Box", "box"))),
    #("path", Ok(ClientType("client.Path", "path"))),
    #("polygon", Ok(ClientType("client.Polygon", "polygon"))),
    #("circle", Ok(ClientType("client.Circle", "circle"))),
    #("tsvector", Ok(ClientType("client.TsVector", "ts_vector"))),
    #("tsquery", Ok(ClientType("client.TsQuery", "ts_query"))),
    #("timetz", Ok(ClientType("client.TimeWithOffset", "time_with_offset"))),
    #("bit", Ok(ClientType("BitArray", "bit_string"))),
    #("varbit", Ok(ClientType("BitArray", "bit_string"))),
    #("tid", Ok(ClientType("#(Int, Int)", "tid"))),
    #("boolean", Ok(BoolType)),
    #("bytea", Ok(BitArrayType)),
    #("timestamp", Ok(TimestampType)),
    #("timestamptz", Ok(TimestampWithTimeZoneType)),
    #("date", Ok(DateType)),
    #("time", Ok(TimeOfDayType)),
    #("interval", Ok(IntervalType)),
    #("interval[]", Ok(ListType(IntervalType))),
    #("positive_int", Ok(IntType)),
    #("money_amount", Ok(NumericType)),
    #("numeric[]", Ok(ListType(NumericType))),
    #("integer[]", Ok(ListType(IntType))),
    #("text[][]", Ok(ListType(StringType))),
    #("mood", Ok(mood)),
    #("mood[]", Ok(ListType(mood))),
    #("mood_domain", Ok(mood)),
    #(
      "invite_role",
      Ok(
        EnumType(
          EnumDefinition("invite_role", "InviteRole", ["owner", "guest"]),
        ),
      ),
    ),
    #("int4range", Ok(RangeType(IntType))),
    #("int8range", Ok(RangeType(IntType))),
    #("numrange", Ok(RangeType(NumericType))),
    #("daterange", Ok(RangeType(DateType))),
    #("tsrange", Ok(RangeType(TimestampType))),
    #("tstzrange", Ok(RangeType(TimestampWithTimeZoneType))),
    #("float_range", Ok(RangeType(FloatType))),
    #("int4range[]", Ok(ListType(RangeType(IntType)))),
    #("address", Ok(address)),
    #("place", Ok(place)),
    #(
      "nested_place",
      Ok(
        CompositeType(
          CompositeDefinition(
            "nested_place",
            "NestedPlace",
            "public.nested_place",
            [#("place", place), #("places", ListType(place))],
          ),
        ),
      ),
    ),
    #(
      "users",
      Ok(
        CompositeType(
          CompositeDefinition("users", "Users", "public.users", [
            #("id", IntType),
            #("email", StringType),
            #("nickname", StringType),
            #("created_at", TimestampWithTimeZoneType),
          ]),
        ),
      ),
    ),
    #("int4multirange", Ok(MultirangeType(IntType))),
    #("nummultirange", Ok(MultirangeType(NumericType))),
    #("tstzmultirange", Ok(MultirangeType(TimestampWithTimeZoneType))),
    #("float_multirange", Ok(MultirangeType(FloatType))),
    #("int4multirange[]", Ok(ListType(MultirangeType(IntType)))),
    #("hstore", Ok(hstore)),
    #("hstore[]", Ok(ListType(hstore))),
    #("vector", Error(Unsupported("vector", "vector"))),
    #("regclass[]", Error(Unsupported("regclass[]", ""))),
    #("record", Error(AnonymousRecord)),
    #("void", Error(Unsupported("void", ""))),
    #("regclass", Error(Unsupported("regclass", ""))),
    #("empty_enum", Error(NoLabels("empty_enum"))),
    #("bad_label", Error(BadLabel("bad_label", "1st"))),
    #("bad_label[]", Error(BadLabel("bad_label", "1st"))),
    #(
      "same_label",
      Error(SameVariant(
        "same_label",
        "in progress",
        "in_progress",
        "InProgress",
      )),
    ),
    #("\"9types\"", Error(BadTypeName("\"9types\""))),
    #("bad_field", Error(BadField("bad_field", "1x"))),
    #("decode_field", Error(BadField("decode_field", "decode"))),
    #("same_field", Error(SameField("same_field", "aB", "a_b"))),
    #(
      "vector_field",
      Error(InField(
        "vector_field",
        "embedding",
        Unsupported("vector", "vector"),
      )),
    ),
  ]
  group(
    "resolve",
    map(cases, fn(example) {
      let #(type_name, expected) = example
      it("resolves " <> type_name <> " to " <> inspect(expected), fn() {
        // Act
        let found = resolve_named(version, type_name)

        // Assert
        found
        |> should
        |> be_equal(expected)
        |> or_fail_with("Expected " <> inspect(expected))
      })
    })
      |> append([
        it("refuses a type with the name citext in another schema", fn() {
          // Act
          let found =
            resolve_found(
              version,
              "select oid::text from pg_type where typname = $1 and typnamespace = 'archive'::regnamespace",
              "citext",
            )

          // Assert
          found
          |> should
          |> be_equal(Error(Unsupported("archive.citext", "")))
          |> or_fail_with("Expected archive.citext to be refused")
        }),
        it("refuses a type that load did not read", fn() {
          // Act
          let found = resolve(empty_types(), 999_999)

          // Assert
          found
          |> should
          |> be_equal(Error(Unsupported("the type with oid 999999", "")))
          |> or_fail_with("Expected the unknown oid")
        }),
        it("fingerprint_types names the types that the types are or hold", fn() {
          // Act
          let found =
            fingerprint_named(version, [
              "nested_place[]", "mood_domain", "archive.mood", "float_range",
              "float_multirange", "int4range", "\"9types\"", "integer",
            ])

          // Assert
          found
          |> should
          |> be_equal([
            "archive.mood", "public.\"9types\"", "public.address",
            "public.float_multirange", "public.float_range", "public.mood",
            "public.nested_place", "public.place",
          ])
          |> or_fail_with("Expected the enums, composite types and ranges")
        }),
      ]),
  )
}

const every_type = [
  IntType,
  FloatType,
  NumericType,
  StringType,
  BoolType,
  BitArrayType,
  TimestampType,
  TimestampWithTimeZoneType,
  DateType,
  TimeOfDayType,
  IntervalType,
  ClientType("client.Uuid", "uuid"),
  ListType(ListType(IntType)),
  RangeType(IntType),
  MultirangeType(DateType),
  mood,
  address,
]

fn text_tests() {
  group("texts", [
    it("type_text writes every type", fn() {
      // Act
      let texts = map(every_type, type_text)

      // Assert
      texts
      |> should
      |> be_equal([
        "Int", "Float", "String", "String", "Bool", "BitArray",
        "client.Timestamp", "client.Timestamp", "client.Date",
        "client.TimeOfDay", "client.Interval", "client.Uuid",
        "List(Option(List(Option(Int))))", "client.Range(Int)",
        "List(client.Range(client.Date))", "database_types.Mood",
        "database_types.Address",
      ])
      |> or_fail_with("Expected the type of each")
    }),
    it("local_type_text writes the generated types with no module", fn() {
      // Act
      let text = local_type_text(ListType(RangeType(mood)))

      // Assert
      text
      |> should
      |> be_equal("List(Option(client.Range(Mood)))")
      |> or_fail_with("Expected the type without database_types")
    }),
    it(
      "parameter_type_text writes the elements of an array without Option",
      fn() {
        // Act
        let text = parameter_type_text(ListType(ListType(mood)), False)

        // Assert
        text
        |> should
        |> be_equal("List(List(database_types.Mood))")
        |> or_fail_with("Expected List(List(database_types.Mood))")
      },
    ),
    it("parameter_type_text writes Option elements with the hint", fn() {
      // Act
      let text = parameter_type_text(ListType(ListType(IntType)), True)

      // Assert
      text
      |> should
      |> be_equal("List(Option(List(Option(Int))))")
      |> or_fail_with("Expected List(Option(List(Option(Int))))")
    }),
    it("parameter_type_text writes a type that is no array as a result", fn() {
      // Act
      let text = parameter_type_text(RangeType(DateType), True)

      // Assert
      text
      |> should
      |> be_equal("client.Range(client.Date)")
      |> or_fail_with("Expected client.Range(client.Date)")
    }),
    it("decoder_text writes every decoder", fn() {
      // Act
      let texts = map(every_type, decoder_text(_, "\"day\""))

      // Assert
      texts
      |> should
      |> be_equal([
        "decode.int", "decode.float", "client.numeric_text_decoder()",
        "decode.string", "decode.bool", "decode.bit_array",
        "client.finite_timestamp(client.timestamp_decoder(), \"day\")",
        "client.finite_timestamp(client.timestamp_with_time_zone_decoder(), \"day\")",
        "client.finite_date(client.calendar_date_decoder(), \"day\")",
        "client.calendar_time_of_day_decoder()",
        "client.finite_interval(client.interval_decoder(), \"day\")",
        "client.uuid_decoder()",
        "decode.list(decode.optional(decode.list(decode.optional(decode.int))))",
        "client.range_decoder(decode.int)",
        "decode.list(client.finite_range(client.range_decoder(client.calendar_date_decoder()), \"day\"))",
        "database_types.mood_decoder()", "database_types.address_decoder()",
      ])
      |> or_fail_with("Expected the decoder of each")
    }),
    it("decoder_text reads a range of a time or a date with finite_range", fn() {
      // Act
      let texts =
        map(
          [
            RangeType(TimestampType),
            RangeType(TimestampWithTimeZoneType),
            RangeType(DateType),
            MultirangeType(TimestampType),
            MultirangeType(TimestampWithTimeZoneType),
            MultirangeType(IntType),
          ],
          decoder_text(_, "\"during\""),
        )

      // Assert
      texts
      |> should
      |> be_equal([
        "client.finite_range(client.range_decoder(client.timestamp_decoder()), \"during\")",
        "client.finite_range(client.range_decoder(client.timestamp_with_time_zone_decoder()), \"during\")",
        "client.finite_range(client.range_decoder(client.calendar_date_decoder()), \"during\")",
        "decode.list(client.finite_range(client.range_decoder(client.timestamp_decoder()), \"during\"))",
        "decode.list(client.finite_range(client.range_decoder(client.timestamp_with_time_zone_decoder()), \"during\"))",
        "client.multirange_decoder(decode.int)",
      ])
      |> or_fail_with("Expected client.finite_range with the column")
    }),
    it("local_decoder_text writes the generated decoders with no module", fn() {
      // Act
      let text = local_decoder_text(RangeType(mood), "\"x\"")

      // Assert
      text
      |> should
      |> be_equal("client.range_decoder(mood_decoder())")
      |> or_fail_with("Expected mood_decoder() without database_types")
    }),
    it("encoder_text writes every value function", fn() {
      // Act
      let texts = map(every_type, encoder_text(_, False))

      // Assert
      texts
      |> should
      |> be_equal([
        "client.int", "client.float", "client.numeric_text", "client.text",
        "client.bool", "client.bytea", "client.timestamp", "client.timestamp",
        "client.calendar_date", "client.calendar_time_of_day", "client.interval",
        "client.uuid", "client.array(client.array(client.int, _), _)",
        "client.range(client.int, _)",
        "client.multirange(client.calendar_date, _)", "database_types.mood",
        "database_types.address",
      ])
      |> or_fail_with("Expected the value function of each")
    }),
    it(
      "local_encoder_text writes the generated value functions with no module",
      fn() {
        // Act
        let texts =
          map(
            [
              address,
              ListType(address),
              RangeType(mood),
              MultirangeType(mood),
              IntType,
            ],
            local_encoder_text,
          )

        // Assert
        texts
        |> should
        |> be_equal([
          "address", "client.array(client.nullable(address, _), _)",
          "client.range(mood, _)", "client.multirange(mood, _)", "client.int",
        ])
        |> or_fail_with("Expected the value functions without database_types")
      },
    ),
    it("encoder_text sends nullable elements with the hint", fn() {
      // Act
      let text = encoder_text(ListType(ListType(IntType)), True)

      // Assert
      text
      |> should
      |> be_equal(
        "client.array(client.nullable(client.array(client.nullable(client.int, _), _), _), _)",
      )
      |> or_fail_with("Expected client.nullable elements")
    }),
    it("encode_call calls the value function", fn() {
      // Act
      let text = encode_call(IntType, "id", False, False)

      // Assert
      text
      |> should
      |> be_equal("client.int(id)")
      |> or_fail_with("Expected client.int(id)")
    }),
    it("encode_call sends a list with client.array", fn() {
      // Act
      let text = encode_call(ListType(IntType), "ids", False, False)

      // Assert
      text
      |> should
      |> be_equal("client.array(client.int, ids)")
      |> or_fail_with("Expected client.array of client.int")
    }),
    it("encode_call sends nullable elements with the hint", fn() {
      // Act
      let text = encode_call(ListType(IntType), "ids", False, True)

      // Assert
      text
      |> should
      |> be_equal("client.array(client.nullable(client.int, _), ids)")
      |> or_fail_with("Expected client.array of client.nullable elements")
    }),
    it("encode_call sends an optional list with client.nullable", fn() {
      // Act
      let text = encode_call(ListType(IntType), "ids", True, False)

      // Assert
      text
      |> should
      |> be_equal("client.nullable(client.array(client.int, _), ids)")
      |> or_fail_with("Expected client.nullable of client.array")
    }),
    it("encode_call sends a range with client.range", fn() {
      // Act
      let text = encode_call(RangeType(NumericType), "valid", False, False)

      // Assert
      text
      |> should
      |> be_equal("client.range(client.numeric_text, valid)")
      |> or_fail_with("Expected client.range of client.numeric_text")
    }),
    it("encode_call sends a multirange with client.multirange", fn() {
      // Act
      let text = encode_call(MultirangeType(IntType), "spans", False, False)

      // Assert
      text
      |> should
      |> be_equal("client.multirange(client.int, spans)")
      |> or_fail_with("Expected client.multirange of client.int")
    }),
    it("encode_call sends an enum with its generated function", fn() {
      // Act
      let text = encode_call(mood, "feeling", False, False)

      // Assert
      text
      |> should
      |> be_equal("database_types.mood(feeling)")
      |> or_fail_with("Expected database_types.mood(feeling)")
    }),
    it("encode_call sends a numeric as text", fn() {
      // Act
      let text = encode_call(NumericType, "amount", False, False)

      // Assert
      text
      |> should
      |> be_equal("client.numeric_text(amount)")
      |> or_fail_with("Expected client.numeric_text(amount)")
    }),
    it("promised_list_text writes a list without Option elements", fn() {
      // Act
      let text = promised_list_text(NumericType)

      // Assert
      text
      |> should
      |> be_equal("List(String)")
      |> or_fail_with("Expected List(String)")
    }),
    it("has_numeric finds a numeric in each type", fn() {
      // Act
      let found =
        map(
          [
            NumericType,
            ListType(NumericType),
            ListType(ListType(NumericType)),
            RangeType(NumericType),
            MultirangeType(NumericType),
            place,
            FloatType,
            ListType(IntType),
            RangeType(IntType),
            address,
            mood,
          ],
          has_numeric,
        )

      // Assert
      found
      |> should
      |> be_equal([
        True, True, True, True, True, True, False, False, False, False, False,
      ])
      |> or_fail_with("Expected True only for a numeric and what holds one")
    }),
    it("definitions finds the generated types inside a type", fn() {
      // Act
      let found = definitions(ListType(place))

      // Assert
      found
      |> should
      |> be_equal([
        GeneratedRecord(place_definition),
        GeneratedRecord(address_definition),
        GeneratedEnum(mood_definition),
      ])
      |> or_fail_with("Expected the composite types and the enum")
    }),
    it("definitions finds no generated type in a client type", fn() {
      // Act
      let found = definitions(MultirangeType(IntervalType))

      // Assert
      found
      |> should
      |> be_equal([])
      |> or_fail_with("Expected no definitions")
    }),
    it("function_base gives the snake case name of a type", fn() {
      // Act
      let found = function_base("MembershipRole")

      // Assert
      found
      |> should
      |> be_equal("membership_role")
      |> or_fail_with("Expected membership_role")
    }),
    it("function_base gives value for a name with no letters", fn() {
      // Act
      let found = function_base("")

      // Assert
      found
      |> should
      |> be_equal("value")
      |> or_fail_with("Expected value")
    }),
    it("label_variant gives the constructor of a label", fn() {
      // Act
      let found = label_variant("in progress")

      // Assert
      found
      |> should
      |> be_equal(Ok("InProgress"))
      |> or_fail_with("Expected InProgress")
    }),
    it("label_variant refuses a label that starts with a digit", fn() {
      // Act
      let found = label_variant("2nd")

      // Assert
      found
      |> should
      |> be_equal(Error(Nil))
      |> or_fail_with("Expected no constructor")
    }),
  ])
}

fn refusal_tests() {
  let cases = [
    #(
      Unsupported("vector", "vector"),
      False,
      "has the PostgreSQL type vector of the extension vector, which dream_model does not support; cast it in the SQL to a supported type, for example x::text",
    ),
    #(
      Unsupported("regclass", ""),
      True,
      "has the PostgreSQL type regclass, which dream_model does not support; cast it in the SQL from a supported type, for example x::text::regclass",
    ),
    #(
      AnonymousRecord,
      False,
      "is an anonymous record (the PostgreSQL type record): it has no field names and no fixed field types, so it has no Gleam type; select each field as its own column, or cast the row to a composite type, for example x::my_type",
    ),
    #(
      BadTypeName("\"9types\""),
      False,
      "has the PostgreSQL type \"9types\", whose name gives no Gleam type name; rename the type in snake case",
    ),
    #(
      NoLabels("empty_enum"),
      False,
      "has the enum empty_enum, which has no labels, and a Gleam type needs at least one constructor; add a label to the enum",
    ),
    #(
      BadLabel("bad_label", "1st"),
      False,
      "has the enum bad_label, whose label '1st' gives no Gleam name; rename the label so that it starts with a letter, for example with ALTER TYPE ... RENAME VALUE",
    ),
    #(
      SameVariant("same_label", "in progress", "in_progress", "InProgress"),
      False,
      "has the enum same_label, whose labels 'in progress' and 'in_progress' both give the Gleam name InProgress; rename one of the labels",
    ),
    #(
      BadField("bad_field", "1x"),
      False,
      "has the composite type bad_field, whose field '1x' gives no Gleam name, or a name that the generated decoder uses (client, decode); rename the field",
    ),
    #(
      SameField("same_field", "aB", "a_b"),
      False,
      "has the composite type same_field, whose fields 'aB' and 'a_b' give the same Gleam name; rename one of the fields",
    ),
    #(
      InField("spans_type", "spans", Unsupported("int4multirange", "")),
      False,
      "has the composite type spans_type, whose field 'spans' has the PostgreSQL type int4multirange, which dream_model does not support; cast it in the SQL to a supported type, for example x.spans::text",
    ),
  ]
  group(
    "refusal_text",
    map(cases, fn(example) {
      let #(refusal, is_parameter, expected) = example
      it("writes " <> inspect(refusal), fn() {
        // Act
        let text = refusal_text(refusal, "x", is_parameter)

        // Assert
        text
        |> should
        |> be_equal(expected)
        |> or_fail_with("Expected the text of the refusal")
      })
    }),
  )
}
