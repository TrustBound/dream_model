//// dream_model writes a typed Gleam module for each folder of `.sql` files
//// in an app. Each function of the module returns its error as data,
//// `dream_errors.Error(PostgresError)`, the error of dream_postgres. For a
//// violation of a hinted unique constraint, the function `violated` of the
//// module gives the constraint as a constructor of a generated type.
////
//// Put the `.sql` files of a model in one folder under `src`, for example
//// `src/app/models/user/find.sql`. The comment lines at the top of a file
//// are hints:
////
//// ### A SQL file with hints <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/user/find.sql"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
////
//// ```sql
//// -- returns: one User
//// select id, email, nickname from users where id = $1
//// ```
////
//// Run the command in the app folder. It reads every folder under `src`
//// that holds `.sql` files, analyzes each statement against the database
//// in the environment variable `DATABASE_URL`, and writes one module for
//// each folder, for example `src/app/models/user.gleam`:
////
//// ### Write the modules <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/scripts/generate-models.sh#L6"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
////
//// ```sh
//// gleam run -m dream_model
//// ```
////
//// `--check` writes nothing. It exits with status 1 when a module is
//// missing or differs from its `.sql` files:
////
//// ### Check the modules <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/scripts/check-models.sh#L6"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
////
//// ```sh
//// gleam run -m dream_model -- --check
//// ```
////
//// Use `gleam run -m dream_model -- --explain` to see each field and
//// parameter type and why it can or cannot be NULL. This reads the
//// database schema without running the SQL or writing model files.
////
//// The settings are in the `[tools.dream_model]` table of the `gleam.toml`
//// of the app. `database_url_variable` names another environment variable,
//// and `models` lists the model folders:
////
//// ### The settings of an app <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/gleam.toml#L23-L24"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
////
//// ```toml
//// [tools.dream_model]
//// database_url_variable = "MODEL_APP_DATABASE_URL"
//// ```
////
//// The generated function of `find.sql` reads one `User`, or gives
//// `dream_errors.NotFound`:
////
//// ### The generated function <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/src/app/models/user.gleam#L130-L138"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
////
//// ```gleam
//// pub fn find(
////   id: Int,
////   connection: Connection,
//// ) -> Result(User, Error(PostgresError)) {
////   query("select id, email, nickname from users where id = $1")
////   |> named("user.find")
////   |> parameter(int, id)
////   |> one(user_row(), connection)
//// }
//// ```
////
//// The guides are on HexDocs: Getting started, Hints, Why is this column
//// Option?, Types, Errors, CI and schema drift, and Command reference.

import dream_model/internal/cli/command

/// Runs the command with the arguments after `--`, in the current folder.
///
/// With no argument, it writes the module of each model folder. With
/// `--check`, it writes nothing, and it exits with status 1 when a module
/// is missing or differs. With `--explain`, it prints each SQL file's types
/// and NULL decisions without changing generated files. All three modes
/// exit with status 1 on a problem.
///
/// ### Run the command in the app folder <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/e2e/model_app/scripts/generate-models.sh#L6"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```sh
/// gleam run -m dream_model
/// ```
///
/// ### Use the generator as an entry point <a href="https://github.com/TrustBound/dream_model/blob/1.0.0/test/snippets/command.gleam"><img align="right" alt="Tested snippet" src="https://img.shields.io/badge/%F0%9F%A7%AA_tested-snippet-lightgreen.svg?style=flat-square"></a>
///
/// ```gleam
/// import dream_model.{main as generate_models}
///
/// pub fn run_generator() -> Nil {
///   generate_models()
/// }
/// ```
pub fn main() -> Nil {
  command.main(arguments(), ".", load_environment_variable, halt)
}

@external(erlang, "dream_model_ffi", "arguments")
fn arguments() -> List(String)

@external(erlang, "dream_model_ffi", "read_environment_variable")
fn load_environment_variable(name: String) -> Result(String, Nil)

@external(erlang, "erlang", "halt")
fn halt(status: Int) -> Nil
