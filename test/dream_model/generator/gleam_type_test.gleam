//// Tests for `dream_model/generator/gleam_type`, on the generator database.

import dream_errors.{type Error}
import dream_model/generator/gleam_type.{
  type GleamType, type Refusal, AnonymousRecord, BadField, BadLabel, BadTypeName,
  CompositeDefinition, CompositeType, EnumDefinition, EnumType, GeneratedEnum,
  GeneratedRecord, InField, ListType, MultirangeType, NoLabels, RangeType,
  SameField, SameVariant, Unsupported, codec_text, definitions, empty_types,
  fingerprint_types, function_base, label_variant, load, local_codec_text,
  local_type_text, optional_codec_text, parameter_codec_text,
  parameter_type_text, promised_codec_text, promised_list_text, refusal_text,
  resolve, standard_modules, type_text,
}
import dream_model/nullability.{
  type Analyzer, catalog_connection, close, connect,
}
import dream_postgres/codec
import dream_postgres/error.{type PostgresError}
import dream_postgres/query.{one, parameter, query}
import dream_postgres/row.{single}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/model_database.{url}
import fixtures/standard_types.{
  bool_type, bytea_type, date_type, float_type, hstore_type, int_type,
  interval_type, numeric_type, point_type, text_type, time_type, timestamp_type,
  timestamp_with_time_zone_type, uuid_type, vector_type,
}
import gleam/list.{append, map}
import gleam/result
import gleam/string.{inspect}

pub fn tests(version: Int) -> TestSuite {
  describe("dream_model/generator/gleam_type", [
    base_tests(version),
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
  resolve_found(version, "select $1::text::regtype::oid", type_name)
}

/// Resolves the type whose oid a query gives.
fn resolve_found(
  version: Int,
  sql: String,
  parameter: String,
) -> Result(GleamType, Refusal) {
  let assert Ok(analyzer) = connect(url(version))
  let assert Ok(oid) = type_oid(analyzer, sql, parameter)
  let assert Ok(types) = load(analyzer, [oid])
  close(analyzer)
  resolve(types, oid)
}

/// The types of the fingerprint of the types that the SQL type names name.
fn fingerprint_named(version: Int, type_names: List(String)) -> List(String) {
  let assert Ok(analyzer) = connect(url(version))
  let oids =
    map(type_names, fn(type_name) {
      let assert Ok(oid) =
        type_oid(analyzer, "select $1::text::regtype::oid", type_name)
      oid
    })
  let assert Ok(types) = load(analyzer, oids)
  close(analyzer)
  fingerprint_types(types, oids)
}

const mood_definition = EnumDefinition("mood", "mood", "Mood", ["happy", "sad"])

const mood = EnumType(mood_definition)

const address_definition =
  CompositeDefinition(
    "address",
    "address",
    "Address",
    "public.address",
    [#("street", text_type), #("city", text_type), #("zip", text_type)],
  )

const address = CompositeType(address_definition)

const place_definition =
  CompositeDefinition(
    "place",
    "place",
    "Place",
    "public.place",
    [
      #("name", text_type),
      #("home", address),
      #("feeling", mood),
      #("tags", ListType(text_type)),
      #("spot", point_type),
      #("amount", numeric_type),
    ],
  )

const place = CompositeType(place_definition)

/// The Gleam type and the codec of each base type of PostgreSQL, as
/// generated code writes them.
const base_cases = [
  #("smallint", "Int", "codec.int"),
  #("integer", "Int", "codec.int"),
  #("bigint", "Int", "codec.int"),
  #("oid", "Int", "codec.int"),
  #("money", "Int", "codec.money"),
  #("pg_lsn", "Int", "codec.log_sequence_number"),
  #("xid8", "Int", "codec.transaction_id"),
  #("real", "Float", "codec.float"),
  #("double precision", "Float", "codec.float"),
  #("numeric", "String", "codec.numeric"),
  #("text", "String", "codec.text"),
  #("varchar", "String", "codec.text"),
  #("char", "String", "codec.text"),
  #("\"char\"", "String", "codec.text"),
  #("name", "String", "codec.text"),
  #("citext", "String", "codec.text"),
  #("xml", "String", "codec.xml"),
  #("jsonpath", "String", "codec.json_path"),
  #("ltree", "String", "codec.label_path"),
  #("lquery", "String", "codec.label_path_query"),
  #("ltxtquery", "String", "codec.label_path_text_query"),
  #("json", "json.Json", "codec.json"),
  #("jsonb", "json.Json", "codec.jsonb"),
  #("uuid", "dream_uuid.Uuid", "codec.uuid"),
  #("inet", "network.IpNetwork", "codec.ip_network"),
  #("cidr", "network.IpNetwork", "codec.ip_network"),
  #("macaddr", "network.MacAddress", "codec.mac_address"),
  #("macaddr8", "network.MacAddress", "codec.mac_address"),
  #("point", "geometry.Point", "codec.point"),
  #("line", "geometry.Line", "codec.line"),
  #("lseg", "geometry.LineSegment", "codec.line_segment"),
  #("box", "geometry.Box", "codec.box"),
  #("path", "geometry.Path", "codec.path"),
  #("polygon", "geometry.Polygon", "codec.polygon"),
  #("circle", "geometry.Circle", "codec.circle"),
  #("tsvector", "text_search.TsVector", "codec.text_search_vector"),
  #("tsquery", "text_search.TsQuery", "codec.text_search_query"),
  #("timetz", "time.TimeWithOffset", "codec.time_with_offset"),
  #("bit", "BitArray", "codec.bit_string"),
  #("varbit", "BitArray", "codec.bit_string"),
  #("tid", "tid.Tid", "codec.tid"),
  #("boolean", "Bool", "codec.bool"),
  #("bytea", "BitArray", "codec.bytea"),
  #("timestamp", "timestamp.Timestamp", "codec.timestamp"),
  #("timestamptz", "timestamp.Timestamp", "codec.timestamp_with_time_zone"),
  #("date", "calendar.Date", "codec.date"),
  #("time", "calendar.TimeOfDay", "codec.time"),
  #("interval", "time.Interval", "codec.interval"),
  #("hstore", "dict.Dict(String, Option(String))", "codec.hstore()"),
  #("vector", "vector.Vector", "codec.vector"),
  #("halfvec", "vector.HalfVector", "codec.half_vector"),
  #("sparsevec", "vector.SparseVector", "codec.sparse_vector"),
  #("positive_int", "Int", "codec.int"),
  #("money_amount", "String", "codec.numeric"),
]

fn base_tests(version: Int) {
  group(
    "resolve, for a base type",
    map(base_cases, fn(example) {
      let #(type_name, gleam_type, codec) = example
      it(
        "reads " <> type_name <> " as " <> gleam_type <> " with " <> codec,
        fn() {
          // Act
          let found =
            resolve_named(version, type_name)
            |> result.map(fn(resolved) {
              #(type_text(resolved), codec_text(resolved))
            })

          // Assert
          found
          |> should
          |> be_equal(Ok(#(gleam_type, codec)))
          |> or_fail_with("Expected " <> gleam_type <> " with " <> codec)
        },
      )
    }),
  )
}

fn resolve_tests(version: Int) {
  let cases = [
    #("interval[]", Ok(ListType(interval_type))),
    #("numeric[]", Ok(ListType(numeric_type))),
    #("integer[]", Ok(ListType(int_type))),
    #("text[][]", Ok(ListType(text_type))),
    #("hstore[]", Ok(ListType(hstore_type))),
    #("mood", Ok(mood)),
    #("mood[]", Ok(ListType(mood))),
    #("mood_domain", Ok(mood)),
    #(
      "invite_role",
      Ok(
        EnumType(
          EnumDefinition("invite_role", "invite_role", "InviteRole", [
            "owner", "guest",
          ]),
        ),
      ),
    ),
    #("int4range", Ok(RangeType(int_type))),
    #("int8range", Ok(RangeType(int_type))),
    #("numrange", Ok(RangeType(numeric_type))),
    #("daterange", Ok(RangeType(date_type))),
    #("tsrange", Ok(RangeType(timestamp_type))),
    #("tstzrange", Ok(RangeType(timestamp_with_time_zone_type))),
    #("float_range", Ok(RangeType(float_type))),
    #("int4range[]", Ok(ListType(RangeType(int_type)))),
    #("address", Ok(address)),
    #("place", Ok(place)),
    #(
      "nested_place",
      Ok(
        CompositeType(
          CompositeDefinition(
            "nested_place",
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
          CompositeDefinition("users", "users", "Users", "public.users", [
            #("id", int_type),
            #("email", text_type),
            #("nickname", text_type),
            #("created_at", timestamp_with_time_zone_type),
          ]),
        ),
      ),
    ),
    #(
      "decode_field",
      Ok(
        CompositeType(
          CompositeDefinition(
            "decode_field",
            "decode_field",
            "DecodeField",
            "public.decode_field",
            [#("decode", int_type)],
          ),
        ),
      ),
    ),
    #(
      "vector_field",
      Ok(
        CompositeType(
          CompositeDefinition(
            "vector_field",
            "vector_field",
            "VectorField",
            "public.vector_field",
            [#("embedding", vector_type)],
          ),
        ),
      ),
    ),
    #("int4multirange", Ok(MultirangeType(int_type))),
    #("nummultirange", Ok(MultirangeType(numeric_type))),
    #("tstzmultirange", Ok(MultirangeType(timestamp_with_time_zone_type))),
    #("float_multirange", Ok(MultirangeType(float_type))),
    #("int4multirange[]", Ok(ListType(MultirangeType(int_type)))),
    #("cube", Error(Unsupported("cube", "cube"))),
    #("regclass[]", Error(Unsupported("regclass[]", ""))),
    #("record", Error(AnonymousRecord)),
    #("void", Error(Unsupported("void", ""))),
    #("regclass", Error(Unsupported("regclass", ""))),
    #("pg_snapshot", Error(Unsupported("pg_snapshot", ""))),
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
    #("same_field", Error(SameField("same_field", "aB", "a_b"))),
    #(
      "cube_field",
      Error(InField("cube_field", "shape", Unsupported("cube", "cube"))),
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
              "select oid from pg_type where typname = $1 and typnamespace = 'archive'::regnamespace",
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
  int_type,
  float_type,
  numeric_type,
  text_type,
  bool_type,
  bytea_type,
  timestamp_type,
  timestamp_with_time_zone_type,
  date_type,
  time_type,
  interval_type,
  uuid_type,
  hstore_type,
  ListType(ListType(int_type)),
  RangeType(int_type),
  MultirangeType(date_type),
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
        "timestamp.Timestamp", "timestamp.Timestamp", "calendar.Date",
        "calendar.TimeOfDay", "time.Interval", "dream_uuid.Uuid",
        "dict.Dict(String, Option(String))", "List(Option(List(Option(Int))))",
        "range.Range(Int)", "List(range.Range(calendar.Date))",
        "database_types.Mood", "database_types.Address",
      ])
      |> or_fail_with("Expected the type of each")
    }),
    it("local_type_text writes the generated types with no module", fn() {
      // Act
      let text = local_type_text(ListType(RangeType(mood)))

      // Assert
      text
      |> should
      |> be_equal("List(Option(range.Range(Mood)))")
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
      let text = parameter_type_text(ListType(ListType(int_type)), True)

      // Assert
      text
      |> should
      |> be_equal("List(Option(List(Option(Int))))")
      |> or_fail_with("Expected List(Option(List(Option(Int))))")
    }),
    it("parameter_type_text writes a type that is no array as a result", fn() {
      // Act
      let text = parameter_type_text(RangeType(date_type), True)

      // Assert
      text
      |> should
      |> be_equal("range.Range(calendar.Date)")
      |> or_fail_with("Expected range.Range(calendar.Date)")
    }),
    it("promised_list_text writes a list without Option elements", fn() {
      // Act
      let text = promised_list_text(numeric_type)

      // Assert
      text
      |> should
      |> be_equal("List(String)")
      |> or_fail_with("Expected List(String)")
    }),
    it("codec_text writes the codec that reads a column of every type", fn() {
      // Act
      let texts = map(every_type, codec_text)

      // Assert
      texts
      |> should
      |> be_equal([
        "codec.int", "codec.float", "codec.numeric", "codec.text", "codec.bool",
        "codec.bytea", "codec.timestamp", "codec.timestamp_with_time_zone",
        "codec.date", "codec.time", "codec.interval", "codec.uuid",
        "codec.hstore()",
        "codec.array(codec.nullable(codec.array(codec.nullable(codec.int))))",
        "codec.range(codec.int)", "codec.multirange(codec.date)",
        "database_types.mood_codec()", "database_types.address_codec()",
      ])
      |> or_fail_with("Expected the codec of each")
    }),
    it("local_codec_text writes the generated codecs with no module", fn() {
      // Act
      let texts =
        map(
          [address, ListType(address), RangeType(mood), MultirangeType(mood)],
          local_codec_text,
        )

      // Assert
      texts
      |> should
      |> be_equal([
        "address_codec()", "codec.array(codec.nullable(address_codec()))",
        "codec.range(mood_codec())", "codec.multirange(mood_codec())",
      ])
      |> or_fail_with("Expected the codecs without database_types")
    }),
    it("promised_codec_text reads an array whose elements are never NULL", fn() {
      // Act
      let text = promised_codec_text(text_type)

      // Assert
      text
      |> should
      |> be_equal("codec.array(codec.text)")
      |> or_fail_with("Expected codec.array(codec.text)")
    }),
    it(
      "parameter_codec_text writes the elements of an array as never NULL",
      fn() {
        // Act
        let text = parameter_codec_text(ListType(ListType(mood)), False)

        // Assert
        text
        |> should
        |> be_equal("codec.array(codec.array(database_types.mood_codec()))")
        |> or_fail_with("Expected arrays with no codec.nullable")
      },
    ),
    it("parameter_codec_text writes nullable elements with the hint", fn() {
      // Act
      let text = parameter_codec_text(ListType(int_type), True)

      // Assert
      text
      |> should
      |> be_equal("codec.array(codec.nullable(codec.int))")
      |> or_fail_with("Expected codec.nullable elements")
    }),
    it("optional_codec_text puts codec.nullable around an optional codec", fn() {
      // Act
      let text = optional_codec_text("codec.int", True)

      // Assert
      text
      |> should
      |> be_equal("codec.nullable(codec.int)")
      |> or_fail_with("Expected codec.nullable(codec.int)")
    }),
    it("optional_codec_text leaves a codec that is not optional", fn() {
      // Act
      let text = optional_codec_text("codec.int", False)

      // Assert
      text
      |> should
      |> be_equal("codec.int")
      |> or_fail_with("Expected codec.int")
    }),
    it("standard_modules names the module of each standard type", fn() {
      // Act
      let modules = standard_modules()

      // Assert
      modules
      |> should
      |> be_equal([
        #("dream_postgres/codec", "codec"),
        #("dream_postgres/geometry", "geometry"),
        #("dream_postgres/json", "json"),
        #("dream_postgres/network", "network"),
        #("dream_postgres/range", "range"),
        #("dream_postgres/text_search", "text_search"),
        #("dream_postgres/tid", "tid"),
        #("dream_postgres/time", "time"),
        #("dream_postgres/vector", "vector"),
        #("dream_uuid", "dream_uuid"),
        #("gleam/dict", "dict"),
        #("gleam/time/calendar", "calendar"),
        #("gleam/time/timestamp", "timestamp"),
      ])
      |> or_fail_with("Expected each module with the last part of its path")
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
    it("definitions finds no generated type in a standard type", fn() {
      // Act
      let found = definitions(MultirangeType(interval_type))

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
      Unsupported("cube", "cube"),
      False,
      "has the PostgreSQL type cube of the extension cube, which dream_model does not support; cast it in the SQL to a supported type, for example x::text",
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
      "has the composite type bad_field, whose field '1x' gives no Gleam name; rename the field",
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

/// The oid of a type, from a query with one text parameter.
fn type_oid(
  analyzer: Analyzer,
  sql: String,
  parameter_text: String,
) -> Result(Int, Error(PostgresError)) {
  query(sql)
  |> parameter(codec.text, parameter_text)
  |> one(single(codec.int), catalog_connection(analyzer))
}
