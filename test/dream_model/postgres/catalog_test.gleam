//// Verify the effects of catalog facts through real SQL. Every example
//// also checks that cache reuse preserves the public decision.

import dream_model/decision.{
  BeforeTrigger, CheckConstraint, ColumnAllowsNull, ColumnIsNotNull,
  CountAggregate, DomainNotNull, GeneratedColumnUsesIt, NotNullInSchema,
  PartitionKey, RelationNotTable, RowLevelSecurity, StoredIntoNullableColumn,
  Table,
}
import dream_model/explanation.{
  type Analysis, load_explanation, start_session, stop_session,
}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, it}
import fixtures/attack_database.{database}
import fixtures/servers.{url}
import gleam/list.{map}

pub fn tests(version: Int) -> TestSuite {
  describe("Catalog decisions exposed to callers", [
    catalog_case(
      "a base table supplies a required column",
      version,
      "select email from users",
      fn(info) {
        let assert [c] = info.columns
        #(c.origin, c.reason)
      },
      #(Table, NotNullInSchema),
    ),
    catalog_case(
      "schema and relation name",
      version,
      "select email from users",
      fn(info) { info.relations },
      ["public.users"],
    ),
    catalog_case(
      "the second users column has the text OID",
      version,
      "select * from users",
      fn(info) {
        let assert [_, c, ..] = info.columns
        #(c.name, c.type_oid, c.not_null)
      },
      #("email", 25, True),
    ),
    catalog_case(
      "a domain column allows a null result",
      version,
      "select email from contacts",
      fn(info) {
        let assert [c] = info.columns
        c.reason
      },
      ColumnAllowsNull,
    ),
    catalog_case(
      "the inherited column is required in every descendant",
      version,
      "select name from animals",
      read_reasons,
      [NotNullInSchema],
    ),
    catalog_case(
      "a child inherits the required name",
      version,
      "select name, bark from dogs",
      read_reasons,
      [NotNullInSchema, ColumnAllowsNull],
    ),
    catalog_case(
      "both referenced columns of a check",
      version,
      "insert into checked(id,code,other) values ($1,$2,$3)",
      read_inputs,
      [ColumnIsNotNull, CheckConstraint, CheckConstraint],
    ),
    catalog_case(
      "the row BEFORE trigger blocks an optional parameter",
      version,
      "insert into users(nickname) values ($1)",
      read_inputs,
      [BeforeTrigger],
    ),
    catalog_case(
      "row level security applies",
      version,
      "insert into secured(note) values ($1)",
      read_inputs,
      [RowLevelSecurity],
    ),
    catalog_case(
      "a column with a NOT NULL domain",
      version,
      "insert into contacts(email,note) values ($1,$2)",
      read_inputs,
      [DomainNotNull, StoredIntoNullableColumn],
    ),
    catalog_case(
      "ordinary text has no domain constraint",
      version,
      "insert into contacts(note) values ($1)",
      read_inputs,
      [StoredIntoNullableColumn],
    ),
    catalog_case(
      "whole row check",
      version,
      "insert into whole_checked(note) values ($1)",
      read_inputs,
      [CheckConstraint],
    ),
    catalog_case(
      "check naming no columns",
      version,
      "insert into free_checked(note) values ($1)",
      read_inputs,
      [CheckConstraint],
    ),
    catalog_case(
      "a partitioned table uses this key column",
      version,
      "insert into keyed(kind) values ($1)",
      read_inputs,
      [PartitionKey],
    ),
    catalog_case(
      "an expression partition key can depend on the input",
      version,
      "insert into keyed_expression(kind) values ($1)",
      read_inputs,
      [PartitionKey],
    ),
    catalog_case(
      "a generated field depends on the input",
      version,
      "insert into gen_from(a) values ($1)",
      read_inputs,
      [GeneratedColumnUsesIt],
    ),
    catalog_case(
      "ignore statement triggers",
      version,
      "insert into statement_triggered(note) values ($1)",
      read_inputs,
      [StoredIntoNullableColumn],
    ),
    catalog_case(
      "ignore AFTER triggers",
      version,
      "insert into after_triggered(note) values ($1)",
      read_inputs,
      [StoredIntoNullableColumn],
    ),
    catalog_case(
      "INSTEAD OF view is not a table",
      version,
      "insert into iot_view(note) values ($1)",
      read_inputs,
      [RelationNotTable("v")],
    ),
    catalog_case(
      "recognize pg_catalog count",
      version,
      "select pg_catalog.count(*) as total from users",
      read_reasons,
      [CountAggregate],
    ),
    catalog_case(
      "varchar length coercion preserves nullability",
      version,
      "insert into sized(label) values ($1::varchar(10))",
      read_inputs,
      [StoredIntoNullableColumn],
    ),
    catalog_case(
      "the server major is part of each explanation",
      version,
      "select 1 as id",
      fn(info) { info.postgres_version },
      version,
    ),
  ])
}

fn read_reasons(info: Analysis) {
  map(info.columns, fn(c) { c.reason })
}

fn read_inputs(info: Analysis) {
  map(info.parameters, fn(p) { p.reason })
}

fn catalog_case(
  name: String,
  version: Int,
  sql: String,
  read: fn(Analysis) -> a,
  expected: a,
) {
  it(name, fn() {
    // Arrange
    let assert Ok(session) = start_session(url(version, database()))
    // Act
    let assert Ok(#(first, next)) = load_explanation(sql, session)
    let assert Ok(#(cached, _)) = load_explanation(sql, next)
    stop_session(session)
    // Assert
    #(read(first), cached)
    |> should
    |> be_equal(#(expected, first))
    |> or_fail_with(
      "Expected identical decisions before and after catalog reuse",
    )
  })
}
