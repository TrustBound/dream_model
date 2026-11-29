//// The node text of a tree of a fuzzer seed on PostgreSQL 16, as
//// `nodeToString` wrote it. With `debug_pretty_print=off`, the lines of
//// the trees of seeds 202 and 303 had 2^19 readings each.

import gleam/int.{to_string}
import simplifile.{read_bits}

/// The node text of the tree of `seed`, from
/// `test/fixtures/fuzz_dump_<seed>.txt`.
pub fn fuzz_dump(seed: Int) -> BitArray {
  let assert Ok(dump) =
    read_bits("test/fixtures/fuzz_dump_" <> to_string(seed) <> ".txt")
  dump
}
