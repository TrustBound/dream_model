//// The Gleam types of a few PostgreSQL base types, as the generator
//// resolves them: each holds the mapping of its standard codec of
//// dream_postgres.

import dream_model/generator/gleam_type.{type GleamType, StandardType}
import dream_postgres/codec.{CodecMapping}

/// The type of `int2`, `int4`, `int8` and `oid`.
pub const int_type: GleamType =
  StandardType(
    CodecMapping(
      ["int2", "int4", "int8", "oid"],
      "Int",
      "int",
      [
        "dream_postgres/codec.{int}",
      ],
    ),
  )

/// The type of `float4` and `float8`.
pub const float_type: GleamType =
  StandardType(
    CodecMapping(
      ["float4", "float8"],
      "Float",
      "float",
      [
        "dream_postgres/codec.{float}",
      ],
    ),
  )

/// The type of `bool`.
pub const bool_type: GleamType =
  StandardType(
    CodecMapping(["bool"], "Bool", "bool", ["dream_postgres/codec.{bool}"]),
  )

/// The type of `text` and the other text types.
pub const text_type: GleamType =
  StandardType(
    CodecMapping(
      ["text", "varchar", "bpchar", "char", "name", "citext"],
      "String",
      "text",
      ["dream_postgres/codec.{text}"],
    ),
  )

/// The type of `bytea`.
pub const bytea_type: GleamType =
  StandardType(
    CodecMapping(
      ["bytea"],
      "BitArray",
      "bytea",
      ["dream_postgres/codec.{bytea}"],
    ),
  )

/// The type of `numeric`.
pub const numeric_type: GleamType =
  StandardType(
    CodecMapping(
      ["numeric"],
      "String",
      "numeric",
      [
        "dream_postgres/codec.{numeric}",
      ],
    ),
  )

/// The type of `uuid`.
pub const uuid_type: GleamType =
  StandardType(
    CodecMapping(
      ["uuid"],
      "Uuid",
      "uuid",
      ["dream_postgres/codec.{uuid}", "dream_uuid.{type Uuid}"],
    ),
  )

/// The type of `date`.
pub const date_type: GleamType =
  StandardType(
    CodecMapping(
      ["date"],
      "Date",
      "date",
      ["dream_postgres/codec.{date}", "gleam/time/calendar.{type Date}"],
    ),
  )

/// The type of `time`.
pub const time_type: GleamType =
  StandardType(
    CodecMapping(
      ["time"],
      "TimeOfDay",
      "time",
      ["dream_postgres/codec.{time}", "gleam/time/calendar.{type TimeOfDay}"],
    ),
  )

/// The type of `timestamp`.
pub const timestamp_type: GleamType =
  StandardType(
    CodecMapping(
      ["timestamp"],
      "Timestamp",
      "timestamp",
      [
        "dream_postgres/codec.{timestamp}",
        "gleam/time/timestamp.{type Timestamp}",
      ],
    ),
  )

/// The type of `timestamptz`.
pub const timestamp_with_time_zone_type: GleamType =
  StandardType(
    CodecMapping(
      ["timestamptz"],
      "Timestamp",
      "timestamp_with_time_zone",
      [
        "dream_postgres/codec.{timestamp_with_time_zone}",
        "gleam/time/timestamp.{type Timestamp}",
      ],
    ),
  )

/// The type of `interval`.
pub const interval_type: GleamType =
  StandardType(
    CodecMapping(
      ["interval"],
      "Interval",
      "interval",
      ["dream_postgres/codec.{interval}", "dream_postgres/time.{type Interval}"],
    ),
  )

/// The type of `point`.
pub const point_type: GleamType =
  StandardType(
    CodecMapping(
      ["point"],
      "Point",
      "point",
      ["dream_postgres/codec.{point}", "dream_postgres/geometry.{type Point}"],
    ),
  )

/// The type of `hstore`.
pub const hstore_type: GleamType =
  StandardType(
    CodecMapping(
      ["hstore"],
      "Dict(String, Option(String))",
      "hstore()",
      [
        "dream_postgres/codec.{hstore}", "gleam/dict.{type Dict}",
        "gleam/option.{type Option}",
      ],
    ),
  )

/// The type of `vector`.
pub const vector_type: GleamType =
  StandardType(
    CodecMapping(
      ["vector"],
      "Vector",
      "vector",
      ["dream_postgres/codec.{vector}", "dream_postgres/vector.{type Vector}"],
    ),
  )
