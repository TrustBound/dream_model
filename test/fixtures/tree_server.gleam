//// A loopback server double. It only forwards to the PostgreSQL fixtures
//// and keeps the current test's two connections in a single session.

import gleam/int.{to_string}

pub type Reply {
  Observe
  ReplaceNotice(lines: BitArray)
  ReplaceConversion(text: String)
  ColumnType(oid: Int)
  WithoutNotice
  ExtraNotice
  IncompleteNotice
  Version(text: String)
}

pub type Server

@external(erlang, "dream_model_tree_server", "observation")
pub fn observation(server: Server) -> #(BitArray, BitArray)

@external(erlang, "dream_model_tree_server", "requested_ids")
pub fn requested_ids(server: Server) -> List(List(Int))

pub fn with_endpoint(
  version: Int,
  database: String,
  schema: String,
  reply: Reply,
  check: fn(String, Server) -> a,
) -> a {
  let #(port, server) = start(version, schema, reply)
  let url =
    "postgresql://dream:dream@127.0.0.1:"
    <> to_string(port)
    <> "/"
    <> database
    <> "?sslmode=disable"
  let found = check(url, server)
  stop(server)
  found
}

@external(erlang, "dream_model_tree_server", "start")
fn start(version: Int, schema: String, reply: Reply) -> #(Int, Server)

@external(erlang, "dream_model_tree_server", "stop")
fn stop(server: Server) -> Nil
