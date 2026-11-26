//// The controller of the README: it gives the result of a generated model
//// function to the client. The model returns data, and the controller
//// picks the status and the text of each error. The message of an error is
//// for developers and logs, so no response shows it.

import app/models/user.{type UserCause, Query, UsersEmailKey, Violated, find}
import dream/http/response.{type Response, text_response}
import dream_errors.{
  type Error, Conflict, Failed, Invalid, NotFound, Timeout, Unavailable,
}
import dream_postgres/client.{type Connection}
import gleam/option.{None}

/// Answers with the email of the user, or with the status and the text of
/// the error.
pub fn show(db: Connection, id: Int) -> Response {
  case find(db, id) {
    Ok(found) -> text_response(200, found.email)
    Error(error) -> error_response(error)
  }
}

/// Creates a user and answers with the email, or with a 409 when the email
/// is taken.
pub fn create(db: Connection, email: String) -> Response {
  case user.create(db, email, None) {
    Ok(created) -> text_response(201, created.email)
    Error(error) -> error_response(error)
  }
}

/// The status and the text of each model error. A violation of a hinted
/// constraint gives a `Conflict` whose cause is `Violated`, with a
/// constructor of `UserConstraint`. The match names each constructor, so a
/// new `-- unique:` hint does not compile until the controller handles it.
fn error_response(error: Error(UserCause)) -> Response {
  case error {
    NotFound(..) -> text_response(404, "User not found")
    Conflict(cause: Violated(constraint:, ..), ..) ->
      case constraint {
        UsersEmailKey -> text_response(409, "Email already taken")
      }
    Conflict(cause: Query(..), ..) -> text_response(409, "Conflict")
    Unavailable(..) -> text_response(503, "Service unavailable")
    Timeout(..) -> text_response(504, "Timed out")
    Invalid(..) -> text_response(422, "Invalid input")
    Failed(..) -> text_response(500, "Internal server error")
  }
}
