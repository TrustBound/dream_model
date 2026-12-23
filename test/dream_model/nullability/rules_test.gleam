//// Check conservative output decisions for unusual PostgreSQL replies.
//// The endpoint also records the catalog parameter arrays sent by Model.

import dream_model/decision.{
  type ColumnReason, type Origin, ColumnNotFound, ColumnUntraceable, Computed,
  CteNotFound, JoinColumnUntraceable, RangeResult, Table,
}
import dream_postgres/codec
import dream_postgres/query.{one, query}
import dream_postgres/row.{single}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/attack_database.{database}
import fixtures/servers.{close, connect}
import fixtures/statement.{read_statement, receive_response}
import fixtures/tree_server.{ReplaceConversion, requested_ids, with_endpoint}
import gleam/int.{to_string}
import gleam/result.{map}

pub fn tests(version: Int) -> TestSuite {
  describe("dream_model/internal/nullability/rules", [
    group("trace_output_columns", [
      trace_case(
        version,
        "a subquery column that the subquery does not hold",
        query_over(
          "{RANGETBLENTRY :rtekind 1 :subquery {QUERY :commandType 1 :targetList <>}}",
        ),
        #(False, Computed, ColumnUntraceable),
      ),
      trace_case(
        version,
        "a relation that the catalog does not hold",
        query_over("{RANGETBLENTRY :rtekind 0 :relid 1 :inh false}"),
        #(False, Table, ColumnNotFound),
      ),
      trace_case(
        version,
        "a join column that the join does not hold",
        query_over("{RANGETBLENTRY :rtekind 2 :joinaliasvars <>}"),
        #(False, Computed, JoinColumnUntraceable),
      ),
      trace_case(
        version,
        "a CTE that the query does not hold",
        query_over("{RANGETBLENTRY :rtekind 6 :ctename x :ctelevelsup 0}"),
        #(False, Computed, CteNotFound),
      ),
      trace_case(
        version,
        "a tuplestore range",
        query_over("{RANGETBLENTRY :rtekind 7}"),
        #(False, Computed, RangeResult("tuplestore")),
      ),
      trace_case(
        version,
        "a result range",
        query_over("{RANGETBLENTRY :rtekind 8}"),
        #(False, Computed, RangeResult("result")),
      ),
      trace_case(
        version,
        "a range kind that the rules do not know",
        query_over("{RANGETBLENTRY :rtekind 42}"),
        #(False, Computed, RangeResult("unknown")),
      ),
      it("a column number that the table does not have", fn() {
        // Arrange
        let connection = connect(version, database())
        let assert Ok(oid) =
          query("select 'users'::regclass::oid")
          |> one(single(codec.int), connection)
        close(connection)
        let tree =
          "{QUERY :canSetTag true :commandType 1 :rtable ({RANGETBLENTRY :rtekind 0 :relid "
          <> to_string(oid)
          <> " :inh false}) :targetList ({TARGETENTRY :expr {VAR :varno 1 :varattno 99 :varlevelsup 0} :resno 1 :resjunk false})}"

        // Act
        let traced =
          with_endpoint(
            version,
            database(),
            "",
            ReplaceConversion("(" <> tree <> ")"),
            fn(url, _) {
              read_statement("select 1 as id", url)
              |> map(fn(info) {
                let assert [c] = info.columns
                #(c.not_null, c.origin, c.reason)
              })
            },
          )

        // Assert
        traced
        |> should
        |> be_equal(Ok(#(False, Table, ColumnNotFound)))
        |> or_fail_with("Expected ColumnNotFound")
      }),
    ]),
    group("get_catalog_oids", [
      it(
        "collects relations, views, aggregates, operator functions and types once",
        fn() {
          // Arrange
          let reply =
            ReplaceConversion(
              "({QUERY :canSetTag true :commandType 1 :rtable ({RANGETBLENTRY :rtekind 0 :relid 10} {RANGETBLENTRY :rtekind 1 :relid 11} {RANGETBLENTRY :rtekind 1 :relid 0} {RANGETBLENTRY :rtekind 0 :relid 10}) :extra ({AGGREF :aggfnoid 2803} {DISTINCTEXPR :opfuncid 67} {COERCETODOMAIN :arg {PARAM :paramkind 0 :paramid 1 :paramtype 25} :resulttype 9000}) :targetList ({TARGETENTRY :expr {CONST :constisnull false} :resno 1 :resjunk false})})",
            )
          // Act
          let ids =
            with_endpoint(version, database(), "", reply, fn(url, server) {
              let assert Ok(_) = read_statement("select 1 as id", url)
              requested_ids(server)
            })
          // Assert
          ids
          |> should
          |> be_equal([[10, 11], [25, 9000], [67, 2803]])
          |> or_fail_with(
            "Expected distinct relation, type and function identifiers",
          )
        },
      ),
    ]),
  ])
}

/// A SELECT of column 1 of the first range entry.
fn query_over(entry: String) -> String {
  "({QUERY :canSetTag true :commandType 1 :setOperations <> :rtable ("
  <> entry
  <> ") :targetList ({TARGETENTRY :expr {VAR :varno 1 :varattno 1 :varlevelsup 0 :varnullingrels (b)} :resno 1 :resjunk false})})"
}

fn trace_case(
  version: Int,
  name: String,
  tree: String,
  expected: #(Bool, Origin, ColumnReason),
) {
  it(name, fn() {
    // Arrange
    let reply = ReplaceConversion(tree)
    // Act
    let response = receive_response(version, "select 1 as id", reply).result
    // Assert
    response
    |> map(fn(info) {
      let assert [c] = info.columns
      #(c.not_null, c.origin, c.reason)
    })
    |> should
    |> be_equal(Ok(expected))
    |> or_fail_with("Expected " <> name <> " to be Option")
  })
}
