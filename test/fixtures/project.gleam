//// Exercise the published generator through a fresh app. Only look at the
//// resulting modules and the diagnostics printed by the CLI.

import fixtures/generator.{type Outcome, run_generator_in}
import fixtures/model_database.{url}
import gleam/int.{parse, to_string}
import gleam/list.{each, filter, length, map}
import gleam/option.{type Option, None, Some}
import gleam/string.{drop_start, split, split_once, starts_with, trim_end}
import simplifile.{create_directory_all, delete, is_file, read, write}

pub type Project {
  Project(version: Int, module: String, files: List(#(String, String)))
}

pub type Module {
  Module(path: String, text: String, notes: List(String))
}

pub type Problem {
  Problem(file: String, line: Int, message: String)
}

pub fn generate_model(project: Project) -> Result(String, List(Problem)) {
  generate_file([project], project.module <> ".gleam")
}

pub fn get_problems(projects: List(Project)) -> List(Problem) {
  let assert [first, ..] = projects
  case generate_file(projects, first.module <> ".gleam") {
    Ok(_) -> []
    Error(problems) -> problems
  }
}

pub fn generate_file(
  projects: List(Project),
  path: String,
) -> Result(String, List(Problem)) {
  case run_project(projects, path) {
    Ok(found) -> {
      let assert Some(file) = found
      Ok(file.text)
    }
    Error(problems) -> Error(problems)
  }
}

pub fn run_project(
  projects: List(Project),
  path: String,
) -> Result(Option(Module), List(Problem)) {
  let assert [first, ..] = projects
  run_project_at(projects, path, url(first.version))
}

pub fn run_project_at(
  projects: List(Project),
  path: String,
  database_url: String,
) -> Result(Option(Module), List(Problem)) {
  let root = create_project(projects)
  let outcome = run_generator_in([], root, [#("DATABASE_URL", database_url)])
  let result = read_outcome(outcome, root, "src/" <> path)
  let assert Ok(Nil) = delete(root)
  result
}

/// Read the public report in a fresh project with the chosen database.
pub fn run_explanation(project: Project, database: String) -> Outcome {
  let root = create_project([project])
  let result =
    run_generator_in(["--explain"], root, [#("DATABASE_URL", database)])
  let assert Ok(Nil) = delete(root)
  result
}

fn create_project(projects: List(Project)) -> String {
  let root = "build/project_tests/" <> to_string(unique_number())
  let assert Ok(Nil) = create_directory_all(root)
  let assert Ok(Nil) =
    write(root <> "/gleam.toml", "name = \"app\"\nversion = \"1.0.0\"\n")
  each(projects, write_model(_, root))
  root
}

@external(erlang, "erlang", "unique_integer")
fn unique_number() -> Int

fn write_model(project: Project, root: String) -> Nil {
  let folder = root <> "/src/" <> project.module
  let assert Ok(Nil) = create_directory_all(folder)
  each(project.files, write_query(_, folder))
}

fn write_query(file: #(String, String), folder: String) -> Nil {
  let assert Ok(Nil) = write(folder <> "/" <> file.0, file.1)
  Nil
}

fn read_outcome(
  outcome: Outcome,
  root: String,
  path: String,
) -> Result(Option(Module), List(Problem)) {
  let absolute = root <> "/" <> path
  case outcome.status {
    0 -> read_generated_file(absolute, path, outcome.output)
    _ -> Error(parse_problems(outcome.output))
  }
}

fn read_generated_file(absolute: String, path: String, output: String) {
  let assert Ok(present) = is_file(absolute)
  case present {
    True -> {
      let assert Ok(text) = read(absolute)
      let notes =
        split(output, "\n")
        |> filter(starts_with(_, "note: "))
        |> map(drop_start(_, 6))
      Ok(Some(Module(path, text, notes)))
    }
    False -> Ok(None)
  }
}

fn parse_problems(output: String) -> List(Problem) {
  let assert Ok(#(lines, summary)) =
    split_once(output, "dream_model wrote nothing: ")
    as output
  let problems = lines |> trim_end |> split("\n") |> map(parse_problem)
  let assert True = summary == to_string(length(problems)) <> " problem(s).\n"
  problems
}

fn parse_problem(line: String) -> Problem {
  let assert Ok(#(file, rest)) = split_once(line, ":")
  let assert Ok(#(digits, message)) = split_once(rest, ": ")
  let assert Ok(number) = parse(digits)
  Problem(file, number, message)
}
