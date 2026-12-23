//// A caller of a generated function. Keep the arguments in the same order
//// as the signature so a reader can paste the example into another module.

import gleam/string.{join}

pub fn format_example(
  module: String,
  name: String,
  arguments: List(String),
) -> String {
  let parameters = join(arguments, ", ")
  join(
    [
      "///",
      "/// ```gleam",
      "/// import " <> module <> ".{" <> name <> "}",
      "///",
      "/// pub fn example(" <> parameters <> ") {",
      "///   " <> name <> "(" <> parameters <> ")",
      "/// }",
      "/// ```",
    ],
    "\n",
  )
}
