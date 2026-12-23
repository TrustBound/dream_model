//// Drive the actual entry point inside a VM. Apply environment changes
//// inside the child only and never consult a developer's database URL.

import dream_test/vm.{
  Halted, Returned, VmOutcome, arguments, directory, new, run, timeout_ms,
}
import snippets/command.{run_generator}

pub type Outcome {
  Outcome(status: Int, output: String)
}

pub fn execute(variables: List(#(String, String))) -> Nil {
  set_environment(variables)
  run_generator()
}

pub fn run_generator_in(
  words: List(String),
  project: String,
  variables: List(#(String, String)),
) -> Outcome {
  let assert Ok(VmOutcome(ending, status, stdout, "")) =
    new()
    |> directory(project)
    |> arguments(words)
    |> timeout_ms(60_000)
    |> run(main: execute, input: variables)
  let assert True = case ending, status {
    Returned, 0 | Halted, 1 -> True
    _, _ -> False
  }
  Outcome(status, stdout)
}

@external(erlang, "dream_model_test_ffi", "set_environment")
fn set_environment(variables: List(#(String, String))) -> Nil
