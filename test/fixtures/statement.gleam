//// Exercise the same interface an editor uses. The server double chooses
//// which response to send. The SQL input and the output remain public.

import dream_errors.{type Error}
import dream_model/explanation.{
  type Analysis, type AnalysisErrorCause, load_explanation, start_session,
  stop_session,
}
import fixtures/servers.{default_database}
import fixtures/tree_server.{type Reply, observation, with_endpoint}
import gleam/result.{map, try}

pub type Report {
  Report(
    result: Result(Analysis, Error(AnalysisErrorCause)),
    lines: BitArray,
    conversion: BitArray,
  )
}

pub fn read_statement(
  sql: String,
  url: String,
) -> Result(Analysis, Error(AnalysisErrorCause)) {
  use session <- try(start_session(url))
  let outcome = load_explanation(sql, session)
  stop_session(session)
  map(outcome, fn(pair) { pair.0 })
}

pub fn receive_response(version: Int, sql: String, response: Reply) -> Report {
  use url, server <- with_endpoint(version, default_database, "", response)
  let result = read_statement(sql, url)
  let #(lines, conversion) = observation(server)
  Report(result, lines, conversion)
}
