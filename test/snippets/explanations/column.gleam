import dream_model/decision.{ColumnAllowsNull, column_reason_to_string}

pub fn explain_nickname() {
  column_reason_to_string(ColumnAllowsNull)
}
