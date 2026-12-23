//// Show how SQL columns and placeholders become Gleam types. Both the
//// types and the decisions come from the analysis used for generation.
//// Do not run the statement, consult old modules or stage new ones.

import dream_model/decision.{
  type ColumnReason, type ParameterReason, ColumnAllowsNull, NotNullInSchema,
  OuterJoinOrGroupingSet, column_reason_to_string, parameter_reason_to_string,
}
import dream_model/internal/analysis/nullability.{type Source}
import dream_model/internal/generator/model.{
  type Unit, format_argument_type_text, format_field_type_text,
  get_output_fields,
}
import dream_model/internal/generator/query.{
  type Argument, type Field, type Query,
}
import gleam/int.{to_string}
import gleam/list.{flat_map, index_map, map, map2, zip}
import gleam/option.{type Option, Some}
import gleam/string.{concat, join, pad_end, replace}

/// Print one entry per file in model order. A statement without a RETURNING
/// clause can still have parameters worth explaining.
pub fn format_explanations(units: List(Unit)) -> String {
  let entries = flat_map(units, format_unit)
  join(entries, "\n") <> "\nNo files written.\n"
}

fn format_unit(unit: Unit) -> List(String) {
  map(unit.queries, format_query)
}

fn format_query(query: Query) -> String {
  let fields = get_output_fields(query)
  let columns = map2(fields, query.column_reasons, format_column)
  let parameters =
    zip(query.arguments, query.parameter_reasons)
    |> index_map(format_parameter)
  query.file <> "\n\n" <> format_columns(columns) <> concat(parameters)
}

fn format_columns(columns: List(String)) -> String {
  case columns {
    [] -> "  No result columns.\n"
    _ -> concat(columns)
  }
}

fn format_column(
  field: Field,
  decision: #(ColumnReason, Option(Source)),
) -> String {
  let #(reason, source) = decision
  format_entry(
    field.name,
    format_field_type_text(field),
    format_reason(reason, source),
  )
}

fn format_parameter(pair: #(Argument, ParameterReason), index: Int) -> String {
  let #(argument, reason) = pair
  let label = "$" <> to_string(index + 1) <> " " <> argument.name
  format_entry(
    label,
    format_argument_type_text(argument),
    parameter_reason_to_string(reason),
  )
}

fn format_entry(name: String, gleam_type: String, reason: String) -> String {
  "  "
  <> pad_end(name, 10, " ")
  <> " "
  <> gleam_type
  <> "\n             "
  <> reason
  <> ".\n"
}

fn format_reason(reason: ColumnReason, source: Option(Source)) -> String {
  case reason, source {
    NotNullInSchema, Some(column) ->
      format_source(column) <> " is declared NOT NULL"
    ColumnAllowsNull, Some(column) -> format_source(column) <> " allows NULL"
    OuterJoinOrGroupingSet, Some(column) -> format_join(column)
    _, _ -> column_reason_to_string(reason)
  }
}

fn format_source(source: Source) -> String {
  let column = source.table <> "." <> source.column
  replace(replace(column, "\n", "\\n"), "\r", "\\r")
}

fn format_join(source: Source) -> String {
  let prefix = case source.not_null {
    True -> format_source(source) <> " is declared NOT NULL, but "
    False -> format_source(source) <> " allows NULL and "
  }
  prefix <> format_join_effect(source.join_kind)
}

fn format_join_effect(kind: String) -> String {
  // PostgreSQL JoinType values on the range-table entry named by
  // varnullingrels. A grouping set can also mark a column as nullable.
  case kind {
    "1" -> "the LEFT JOIN can leave this side without a matching row"
    "2" -> "the FULL JOIN can leave this side without a matching row"
    "3" -> "the RIGHT JOIN can leave this side without a matching row"
    _ -> "an outer join or grouping set can omit its value"
  }
}
