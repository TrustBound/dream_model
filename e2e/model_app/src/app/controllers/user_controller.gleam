//// The controller of the README: it gives the result of a generated model
//// function to the client. The model returns data, and the controller
//// picks the status and the text of each error. The message of an error is
//// for developers and logs, so no response shows it.

import app/models/user.{UsersEmailKey, find, violated}
import dream/http/response.{type Response, text_response}
import dream_errors.{
  type Error, Conflict, Failed, Invalid, NotFound, Retry, Timeout, Unavailable,
}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection}
import gleam/option.{None, Some}

/// Answers with the email of the user, or with the status and the text of
/// the error.
///
/// ```gleam
/// import app/controllers/user_controller.{show}
///
/// pub fn example(id, connection) {
///   show(id, connection)
/// }
/// ```
pub fn show(id: Int, connection: Connection) -> Response {
  case find(id, connection) {
    Ok(found) -> text_response(200, found.email)
    Error(error) -> error_response(error)
  }
}

/// Creates a user and answers with the email, or with a 409 when the email
/// is taken.
///
/// ```gleam
/// import app/controllers/user_controller.{create}
///
/// pub fn example(email, connection) {
///   create(email, connection)
/// }
/// ```
pub fn create(email: String, connection: Connection) -> Response {
  case user.create(email, None, connection) {
    Ok(created) -> text_response(201, created.email)
    Error(error) -> error_response(error)
  }
}

/// The status and the text of each model error. A violation of a unique
/// constraint gives a `Conflict`, and `violated` gives the constructor of
/// `UserConstraint` of a hinted constraint. The match names each
/// constructor, so a new `-- unique:` hint does not compile until the
/// controller handles it.
fn error_response(error: Error(PostgresError)) -> Response {
  case error, violated(error) {
    NotFound(..), _ -> text_response(404, "User not found")
    Conflict(..), Some(UsersEmailKey) ->
      text_response(409, "Email already taken")
    Conflict(..), None -> text_response(409, "Conflict")
    Retry(..), _ | Unavailable(..), _ ->
      text_response(503, "Service unavailable")
    Timeout(..), _ -> text_response(504, "Timed out")
    Invalid(..), _ -> text_response(422, "Invalid input")
    Failed(..), _ -> text_response(500, "Internal server error")
  }
}
