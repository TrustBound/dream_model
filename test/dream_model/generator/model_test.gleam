//// Tests for `dream_model/generator/model`, with SQL files analyzed on the
//// generator database. The end-to-end tests compare whole formatted
//// modules; these tests check the refusals and single parts of the text.

import dream_model/generator/model.{type Unit, Unit}
import dream_model/generator/name
import dream_model/generator/query.{Model, Problem}
import dream_model/nullability
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/model_database
import gleam/list.{filter}
import gleam/result
import gleam/string.{split, split_once, starts_with}

pub fn tests(version: Int) -> TestSuite {
  describe("dream_model/generator/model", [
    check_types_tests(version),
    render_tests(version),
  ])
}

/// Analyzes SQL files of one model folder, each as `#(file, sql)`.
fn make_unit(
  version: Int,
  module: String,
  files: List(#(String, String)),
) -> Unit {
  let assert Ok(analyzer) = nullability.connect(model_database.url(version))
  let folder = "src/" <> module
  let folder_name = string.split(module, "/") |> list.last |> result.unwrap("")
  let model_info = Model(module:, type_name: name.to_type_name(folder_name))
  let #(queries, analyzer) =
    list.fold(files, #([], analyzer), fn(state, file) {
      let #(queries, analyzer) = state
      let #(found, analyzer) =
        query.analyze(analyzer, model_info, folder <> "/" <> file.0, file.1)
      let assert Ok(found) = found
      #([found, ..queries], analyzer)
    })
  let _ = nullability.close(analyzer)
  Unit(model: model_info, folder:, queries: list.reverse(queries))
}

fn refused_names_case(
  version: Int,
  name: String,
  module: String,
  files: List(#(String, String)),
  expected: List(query.Problem),
) {
  it(name, fn() {
    // Arrange
    let unit = make_unit(version, module, files)

    // Act
    let text = model.render(unit, "abc")

    // Assert
    text
    |> should
    |> be_equal(Error(expected))
    |> or_fail_with("Expected the refused names")
  })
}

const find_user = #(
  "find.sql",
  "-- returns: one User\nselect id, email, nickname from users where id = $1",
)

fn check_types_tests(version: Int) {
  group("check_types", [
    it("accepts two files that give one type the same fields", fn() {
      // Arrange
      let unit =
        make_unit(version, "app/models/user", [
          find_user,
          #("list.sql", "select id, email, nickname from users"),
        ])

      // Act
      let problems = model.check_types([unit])

      // Assert
      problems
      |> should
      |> be_equal([])
      |> or_fail_with("Expected no problem")
    }),
    it("refuses a field with another type", fn() {
      // Arrange
      let unit =
        make_unit(version, "app/models/user", [
          find_user,
          #(
            "list.sql",
            "-- returns: many User\nselect id, email, coalesce(nickname, '') as nickname from users",
          ),
        ])

      // Act
      let problems = model.check_types([unit])

      // Assert
      problems
      |> should
      |> be_equal([
        Problem(
          "src/app/models/user/list.sql",
          1,
          "the type User has the field 'nickname: String' here, and 'nickname: Option(String)' in src/app/models/user/find.sql; every file that returns one type must give it the same fields, in the same order, with the same types",
        ),
      ])
      |> or_fail_with("Expected the field that differs")
    }),
    it("refuses fewer fields", fn() {
      // Arrange
      let unit =
        make_unit(version, "app/models/user", [
          find_user,
          #("list.sql", "-- returns: many User\nselect id, email from users"),
        ])

      // Act
      let problems = model.check_types([unit])

      // Assert
      problems
      |> should
      |> be_equal([
        Problem(
          "src/app/models/user/list.sql",
          1,
          "the type User has no field 'nickname: Option(String)' here, and src/app/models/user/find.sql has it; every file that returns one type must give it the same fields, in the same order, with the same types",
        ),
      ])
      |> or_fail_with("Expected the missing field")
    }),
    it("refuses more fields", fn() {
      // Arrange
      let unit =
        make_unit(version, "app/models/user", [
          find_user,
          #(
            "list.sql",
            "-- returns: many User\nselect id, email, nickname, created_at from users",
          ),
        ])

      // Act
      let problems = model.check_types([unit])

      // Assert
      problems
      |> should
      |> be_equal([
        Problem(
          "src/app/models/user/list.sql",
          1,
          "the type User has the field 'created_at: timestamp.Timestamp' here, and src/app/models/user/find.sql does not; every file that returns one type must give it the same fields, in the same order, with the same types",
        ),
      ])
      |> or_fail_with("Expected the extra field")
    }),
    it("refuses a type of a module that is not a model of the run", fn() {
      // Arrange
      let unit =
        make_unit(version, "app/models/post", [
          #(
            "authors.sql",
            "-- returns: many app/models/user.User\nselect id, email, nickname from users",
          ),
        ])

      // Act
      let problems = model.check_types([unit])

      // Assert
      problems
      |> should
      |> be_equal([
        Problem(
          "src/app/models/post/authors.sql",
          1,
          "app/models/user is not a model that dream_model generates in this run; the type app/models/user.User must come from a model folder",
        ),
      ])
      |> or_fail_with("Expected the unknown model")
    }),
    it("refuses a type that no file of its model returns", fn() {
      // Arrange
      let users =
        make_unit(version, "app/models/user", [
          #("count.sql", "-- returns: one\nselect count(*) as total from users"),
        ])
      let posts =
        make_unit(version, "app/models/post", [
          #(
            "authors.sql",
            "-- returns: many app/models/user.User\nselect id, email, nickname from users",
          ),
        ])

      // Act
      let problems = model.check_types([users, posts])

      // Assert
      problems
      |> should
      |> be_equal([
        Problem(
          "src/app/models/post/authors.sql",
          1,
          "no .sql file of app/models/user returns the type User; name a type that a file of that model returns",
        ),
      ])
      |> or_fail_with("Expected the missing type")
    }),
    it("sorts the problems of every file", fn() {
      // Arrange
      let unit =
        make_unit(version, "app/models/user", [
          find_user,
          #("list.sql", "-- returns: many User\nselect id, email from users"),
          #(
            "authors.sql",
            "-- returns: many app/models/other.Other\nselect id from users",
          ),
        ])

      // Act
      let files =
        model.check_types([unit])
        |> list.map(fn(problem) { problem.file })

      // Assert
      files
      |> should
      |> be_equal([
        "src/app/models/user/authors.sql",
        "src/app/models/user/list.sql",
      ])
      |> or_fail_with("Expected the problems in the order of the files")
    }),
    it("accepts a type of the model named by its own module", fn() {
      // Arrange
      let unit =
        make_unit(version, "app/models/user", [
          find_user,
          #(
            "list.sql",
            "-- returns: many app/models/user.User\nselect id, email, nickname from users",
          ),
        ])

      // Act
      let problems = model.check_types([unit])

      // Assert
      problems
      |> should
      |> be_equal([])
      |> or_fail_with("Expected no problem")
    }),
  ])
}

fn render_tests(version: Int) {
  group("render", [
    it("writes a module with one scalar function", fn() {
      // Arrange
      let unit =
        make_unit(version, "app/models/user", [
          #("count.sql", "-- returns: one\nselect count(*) as total from users"),
        ])

      // Act
      let text = model.render(unit, "abc")

      // Assert
      text
      |> should
      |> be_equal(Ok(count_module))
      |> or_fail_with("Expected the count module")
    }),
    it("imports a codec bare only when no parameter has its name", fn() {
      // Arrange
      let named_int =
        make_unit(version, "app/models/user", [
          #(
            "total.sql",
            "-- returns: one\n-- params: int\nselect count(*) as total from users where id = $1",
          ),
        ])
      let plain =
        make_unit(version, "app/models/user", [
          #("count.sql", "-- returns: one\nselect count(*) as total from users"),
        ])

      // Act
      let found = #(
        model.render(named_int, "abc")
          |> result.map(import_lines)
          |> result.map(
            filter(_, starts_with(_, "import dream_postgres/codec")),
          ),
        model.render(plain, "abc")
          |> result.map(import_lines)
          |> result.map(
            filter(_, starts_with(_, "import dream_postgres/codec")),
          ),
      )

      // Assert
      found
      |> should
      |> be_equal(#(
        Ok(["import dream_postgres/codec.{get_codec_placeholder}"]),
        Ok(["import dream_postgres/codec.{int}"]),
      ))
      |> or_fail_with(
        "Expected codec.int with its module in the first module, and int in the second",
      )
    }),
    it(
      "reads a column with a not null promise with the reader of its type",
      fn() {
        // Arrange
        let unit =
          make_unit(version, "app/models/user", [
            #(
              "count.sql",
              "-- returns: one Total\nselect count(*) as total from users",
            ),
            #(
              "sum.sql",
              "-- returns: one Total\n-- not null: total\nselect sum(id)::int as total from users",
            ),
          ])

        // Act
        let text =
          model.render(unit, "abc")
          |> result.map(fn(module) {
            last_line_of(function_text(module, "sum"))
          })

        // Assert
        text
        |> should
        |> be_equal(Ok("  |> one(total_row(), connection)"))
        |> or_fail_with(
          "Expected the reader total_row, whose codec refuses a NULL",
        )
      },
    ),
    it("reads a numeric column as exact text", fn() {
      // Arrange
      let unit =
        make_unit(version, "app/models/price", [
          #(
            "amount.sql",
            "-- returns: one\nselect amount from prices where id = $1",
          ),
        ])

      // Act
      let text =
        model.render(unit, "abc") |> result.map(function_text(_, "amount"))

      // Assert
      text
      |> should
      |> be_equal(Ok(
        "pub fn amount(connection: Connection, id: Int) -> Result(String, Error(PostgresError)) {\n  query(\"select amount from prices where id = $1\")\n  |> named(\"price.amount\")\n  |> parameter(int, id)\n  |> one(single(numeric), connection)\n}",
      ))
      |> or_fail_with("Expected the amount function")
    }),
    it(
      "sends a numeric parameter as text, and gives the number of changed rows",
      fn() {
        // Arrange
        let unit =
          make_unit(version, "app/models/price", [
            #(
              "cheaper.sql",
              "-- returns: none\nupdate prices set cost = $2 where amount < $1",
            ),
          ])

        // Act
        let text =
          model.render(unit, "abc") |> result.map(function_text(_, "cheaper"))

        // Assert
        text
        |> should
        |> be_equal(Ok(
          "pub fn cheaper(connection: Connection, amount: String, cost: Option(String)) -> Result(Int, Error(PostgresError)) {\n  query(\"update prices set cost = $2 where amount < $1\")\n  |> named(\"price.cheaper\")\n  |> parameter(numeric, amount)\n  |> parameter(nullable(numeric), cost)\n  |> affected(connection)\n}",
        ))
        |> or_fail_with("Expected the cheaper function")
      },
    ),
    it("reads the promised elements of an array column as never NULL", fn() {
      // Arrange
      let unit =
        make_unit(version, "app/models/price", [
          #(
            "tags.sql",
            "-- returns: one\n-- not null elements: labels\nselect labels from prices where id = $1",
          ),
        ])

      // Act
      let text =
        model.render(unit, "abc") |> result.map(function_text(_, "tags"))

      // Assert
      text
      |> should
      |> be_equal(Ok(
        "pub fn tags(connection: Connection, id: Int) -> Result(Option(List(String)), Error(PostgresError)) {\n  query(\"select labels from prices where id = $1\")\n  |> named(\"price.tags\")\n  |> parameter(int, id)\n  |> one(single(nullable(array(text))), connection)\n}",
      ))
      |> or_fail_with("Expected the tags function")
    }),
    it("reads the promised elements in the reader of a record", fn() {
      // Arrange
      let unit =
        make_unit(version, "app/models/price", [
          #(
            "find.sql",
            "-- returns: one\n-- not null elements: tags\nselect id, tags, history from prices where id = $1",
          ),
        ])

      // Act
      let text =
        model.render(unit, "abc")
        |> result.map(function_text(_, "price_row"))

      // Assert
      text
      |> should
      |> be_equal(Ok(
        "fn price_row() -> Row(Price) {\n  use id <- column(int)\n  use tags <- column(array(text))\n  use history <- column(nullable(array(nullable(numeric))))\n  row(Price(id:, tags:, history:))\n}",
      ))
      |> or_fail_with("Expected the reader of Price")
    }),
    it("imports Option for a NOT NULL array of Option elements", fn() {
      // Arrange
      let unit =
        make_unit(version, "app/models/price", [
          #(
            "tags.sql",
            "-- returns: one\nselect tags from prices where id = $1",
          ),
        ])

      // Act
      let text = model.render(unit, "abc") |> result.unwrap("")

      // Assert
      import_lines(text)
      |> filter(starts_with(_, "import gleam/option"))
      |> should
      |> be_equal(["import gleam/option.{type Option}"])
      |> or_fail_with("Expected the import of Option")
    }),
    it("imports Option for an array parameter with nullable elements", fn() {
      // Arrange
      let unit =
        make_unit(version, "app/models/price", [
          #(
            "set_tags.sql",
            "-- returns: none\n-- params: tags, id\n-- nullable elements: tags\nupdate prices set tags = $1 where id = $2",
          ),
        ])

      // Act
      let text = model.render(unit, "abc") |> result.unwrap("")

      // Assert
      import_lines(text)
      |> filter(starts_with(_, "import gleam/option"))
      |> should
      |> be_equal(["import gleam/option.{type Option}"])
      |> or_fail_with("Expected the import of Option")
    }),
    it(
      "sends an array parameter with nullable elements through codec.nullable",
      fn() {
        // Arrange
        let unit =
          make_unit(version, "app/models/price", [
            #(
              "set_tags.sql",
              "-- returns: none\n-- params: tags, id\n-- nullable elements: tags\nupdate prices set tags = $1 where id = $2",
            ),
          ])

        // Act
        let text = model.render(unit, "abc") |> result.unwrap("")

        // Assert
        string.contains(text, "|> parameter(array(nullable(text)), tags)")
        |> should
        |> be_equal(True)
        |> or_fail_with("Expected array(nullable(text)), tags")
      },
    ),
    it("imports the generated types from database_types of the folder", fn() {
      // Arrange
      let unit =
        make_unit(version, "app/models/sample", [
          #(
            "feeling.sql",
            "-- returns: one\nselect feeling from samples where id = $1",
          ),
        ])

      // Act
      let text = model.render(unit, "abc") |> result.unwrap("")

      // Assert
      import_lines(text)
      |> filter(starts_with(_, "import app/models/database_types"))
      |> should
      |> be_equal(["import app/models/database_types.{type Mood, mood_codec}"])
      |> or_fail_with("Expected the import of Mood")
    }),
    it("types_module gives database_types for a model folder in src", fn() {
      // Act
      let found = model.types_module("src/user")

      // Assert
      found
      |> should
      |> be_equal("database_types")
      |> or_fail_with("Expected database_types")
    }),
    it("imports no row module for a module with no result columns", fn() {
      // Arrange
      let unit =
        make_unit(version, "app/models/post", [
          #("delete.sql", "delete from posts where id = $1"),
        ])

      // Act
      let text = model.render(unit, "abc") |> result.unwrap("")

      // Assert
      import_lines(text)
      |> filter(starts_with(_, "import dream_postgres/row"))
      |> should
      |> be_equal([])
      |> or_fail_with("Expected no import of dream_postgres/row")
    }),
    it("lists the check of each query, with a placeholder for each value", fn() {
      // Arrange
      let unit =
        make_unit(version, "app/models/post", [
          #("delete.sql", "delete from posts where id = $1"),
          #(
            "find.sql",
            "-- returns: maybe\nselect id, title from posts where id = $1",
          ),
        ])

      // Act
      let text =
        model.render(unit, "abc") |> result.map(function_text(_, "queries"))

      // Assert
      text
      |> should
      |> be_equal(Ok(
        "pub fn queries() -> List(QueryCheck) {\n  [\n    query(\"delete from posts where id = $1\")\n    |> named(\"post.delete\")\n    |> parameter(int, get_codec_placeholder(int))\n    |> command_check,\n    query(\"select id, title from posts where id = $1\")\n    |> named(\"post.find\")\n    |> parameter(int, get_codec_placeholder(int))\n    |> query_check(post_row())\n  ]\n}",
      ))
      |> or_fail_with("Expected a command check and a query check")
    }),
    it("refuses a function name that the module uses itself", fn() {
      // Arrange
      let unit =
        make_unit(version, "app/models/user", [
          #(
            "queries.sql",
            "-- returns: one\nselect count(*) as total from users",
          ),
        ])

      // Act
      let text = model.render(unit, "abc")

      // Assert
      text
      |> should
      |> be_equal(
        Error([
          Problem(
            "src/app/models/user/queries.sql",
            1,
            "the function name 'queries' is a name that the generated module uses itself; rename the file",
          ),
        ]),
      )
      |> or_fail_with("Expected the refused function name")
    }),
    it("refuses a function name that a row reader of the module has", fn() {
      // Arrange
      let unit =
        make_unit(version, "app/models/user", [
          #("find.sql", "-- returns: one\nselect id, email from users"),
          #(
            "user_row.sql",
            "-- returns: one\nselect count(*) as total from users",
          ),
        ])

      // Act
      let text = model.render(unit, "abc")

      // Assert
      text
      |> should
      |> be_equal(
        Error([
          Problem(
            "src/app/models/user/user_row.sql",
            1,
            "the function name 'user_row' is a name that the generated module uses itself; rename the file",
          ),
        ]),
      )
      |> or_fail_with("Expected the refused function name")
    }),
    it(
      "refuses a parameter with the name of the row reader of its function",
      fn() {
        // Arrange
        let unit =
          make_unit(version, "app/models/user", [
            #(
              "find.sql",
              "-- returns: one\n-- params: user_row\nselect id, email from users where id = $1",
            ),
          ])

        // Act
        let text = model.render(unit, "abc")

        // Assert
        text
        |> should
        |> be_equal(
          Error([
            Problem(
              "src/app/models/user/find.sql",
              1,
              "the parameter name 'user_row' is the name of the row reader of the generated function; choose another name with a '-- params:' hint",
            ),
          ]),
        )
        |> or_fail_with("Expected the refused parameter name")
      },
    ),
    it("refuses an import whose alias another import uses", fn() {
      // Arrange
      let unit =
        make_unit(version, "app/models/thing", [
          #("count.sql", "-- returns: one\nselect count(*) as total from users"),
          #(
            "authors.sql",
            "-- returns: many app/models/user.User\nselect id, email, nickname from users",
          ),
          #(
            "admins.sql",
            "-- returns: many admin/codec.Codec\nselect id from users",
          ),
        ])

      // Act
      let text = model.render(unit, "abc")

      // Assert
      text
      |> should
      |> be_equal(
        Error([
          Problem(
            "src/app/models/thing/admins.sql",
            1,
            "the module admin/codec would be imported as 'codec', which another import of this model uses; name the type of another model whose module ends in another name",
          ),
        ]),
      )
      |> or_fail_with("Expected the refused alias")
    }),
    it("refuses a field with the name of an imported module", fn() {
      // Arrange
      let unit =
        make_unit(version, "app/models/post", [
          #(
            "authors.sql",
            "-- returns: many app/models/user.User\nselect id, email as user from users",
          ),
        ])

      // Act
      let text = model.render(unit, "abc")

      // Assert
      text
      |> should
      |> be_equal(
        Error([
          Problem(
            "src/app/models/post/authors.sql",
            1,
            "the field 'user' has the name of the imported module app/models/user, which its row reader uses; rename the column with AS in the SQL",
          ),
        ]),
      )
      |> or_fail_with("Expected the refused field")
    }),
    refused_names_case(
      version,
      "refuses a type name that the module imports",
      "app/models/user",
      [#("find.sql", "-- returns: one Error\nselect id, email from users")],
      [
        Problem(
          "src/app/models/user/find.sql",
          1,
          "the type name 'Error' is a type or a constructor of the Gleam prelude or of an import of the generated module; write another type name in the 'returns' hint, for example 'returns: one ErrorRow', or rename the model folder",
        ),
      ],
    ),
    refused_names_case(
      version,
      "refuses the type name of a folder named list",
      "app/models/list",
      [#("all.sql", "\n-- returns: many\nselect id, email from users")],
      [
        Problem(
          "src/app/models/list/all.sql",
          2,
          "the type name 'List' is a type or a constructor of the Gleam prelude or of an import of the generated module; write another type name in the 'returns' hint, for example 'returns: one ListRow', or rename the model folder",
        ),
      ],
    ),
    refused_names_case(
      version,
      "refuses two types that would get one row reader",
      "app/models/post",
      [
        #("local.sql", "-- returns: many UserUser\nselect id, email from users"),
        #(
          "imported.sql",
          "-- returns: many app/models/user.User\nselect id, email, nickname from users",
        ),
      ],
      [
        Problem(
          "src/app/models/post/imported.sql",
          1,
          "the types UserUser and user.User would both get the row reader user_user_row; rename one of the types",
        ),
      ],
    ),
    it("writes a constructor for each constraint that a file hints", fn() {
      // Arrange
      let unit =
        make_unit(version, "app/models/user", [
          #(
            "create.sql",
            "-- returns: one\n-- unique: users_email_key\ninsert into users (email) values ($1) returning id",
          ),
          #(
            "move.sql",
            "-- unique: users_pkey, users_email_key\nupdate users set id = $1, email = $2 where nickname = $3",
          ),
        ])

      // Act
      let text =
        model.render(unit, "abc") |> result.map(type_text(_, "UserConstraint"))

      // Assert
      text
      |> should
      |> be_equal(Ok(
        "pub type UserConstraint {\n  UsersEmailKey\n  UsersPkey\n}",
      ))
      |> or_fail_with("Expected a constructor for each hinted constraint")
    }),
    it("writes violated, which names each hinted constraint of an error", fn() {
      // Arrange
      let unit =
        make_unit(version, "app/models/user", [
          #(
            "create.sql",
            "-- returns: one\n-- unique: users_email_key\ninsert into users (email) values ($1) returning id",
          ),
          #(
            "move.sql",
            "-- unique: users_pkey, users_email_key\nupdate users set id = $1, email = $2 where nickname = $3",
          ),
        ])

      // Act
      let text =
        model.render(unit, "abc") |> result.map(function_text(_, "violated"))

      // Assert
      text
      |> should
      |> be_equal(Ok(
        "pub fn violated(\n  error: Error(PostgresError),\n) -> Option(UserConstraint) {\n  case get_constraint_name(error) {\n    Some(\"users_email_key\") -> Some(UsersEmailKey)\n    Some(\"users_pkey\") -> Some(UsersPkey)\n    Some(_) | None -> None\n  }\n}",
      ))
      |> or_fail_with("Expected a branch for each hinted constraint")
    }),
    it("writes no constraint type for a model with no hint", fn() {
      // Arrange
      let unit =
        make_unit(version, "app/models/user", [
          #("count.sql", "-- returns: one\nselect count(*) as total from users"),
        ])

      // Act
      let text =
        model.render(unit, "abc")
        |> result.map(string.contains(_, "UserConstraint"))

      // Assert
      text
      |> should
      |> be_equal(Ok(False))
      |> or_fail_with("Expected no constraint type")
    }),
    it("writes no violated function for a model with no hint", fn() {
      // Arrange
      let unit =
        make_unit(version, "app/models/user", [
          #("count.sql", "-- returns: one\nselect count(*) as total from users"),
        ])

      // Act
      let text =
        model.render(unit, "abc")
        |> result.map(string.contains(_, "fn violated("))

      // Assert
      text
      |> should
      |> be_equal(Ok(False))
      |> or_fail_with("Expected no violated function")
    }),
    refused_names_case(
      version,
      "refuses a constraint name that gives no Gleam name",
      "app/models/user",
      [
        #(
          "add.sql",
          "-- unique: 9lives_key\ninsert into constraint_names (id) values ($1)",
        ),
      ],
      [
        Problem(
          "src/app/models/user/add.sql",
          1,
          "the unique constraint '9lives_key' gives no Gleam constructor name, because the name holds no letter or digit, or starts with a digit; rename the constraint in the schema",
        ),
      ],
    ),
    refused_names_case(
      version,
      "refuses a constraint that gives a constructor of the prelude",
      "app/models/user",
      [
        #(
          "add.sql",
          "-- unique: ok\ninsert into constraint_names (id) values ($1)",
        ),
      ],
      [
        Problem(
          "src/app/models/user/add.sql",
          1,
          "the unique constraint 'ok' gives the constructor Ok, which is a type or a constructor of the Gleam prelude or of an import of the generated module; rename the constraint in the schema",
        ),
      ],
    ),
    refused_names_case(
      version,
      "refuses a constraint that gives the name of a record type",
      "app/models/user",
      [
        #(
          "add.sql",
          "-- returns: one Row\n-- unique: row\ninsert into constraint_names (id) values ($1) returning id",
        ),
      ],
      [
        Problem(
          "src/app/models/user/add.sql",
          1,
          "the unique constraint 'row' gives the constructor Row, which is the name of the record type Row of the generated module; rename the constraint in the schema",
        ),
      ],
    ),
    refused_names_case(
      version,
      "refuses two constraints that give one constructor",
      "app/models/user",
      [
        #(
          "add.sql",
          "-- unique: a_b\ninsert into constraint_names (id) values ($1)",
        ),
        #(
          "put.sql",
          "-- unique: aB\ninsert into constraint_names (id) values ($1)",
        ),
      ],
      [
        Problem(
          "src/app/models/user/add.sql",
          1,
          "the unique constraint 'a_b' gives the constructor AB, and so does the unique constraint 'aB'; rename one of them in the schema",
        ),
      ],
    ),
    refused_names_case(
      version,
      "refuses a record type with the name of the constraint type",
      "app/models/user",
      [
        #(
          "find.sql",
          "-- returns: one UserConstraint\n-- unique: users_email_key\ninsert into users (email) values ($1) returning id",
        ),
      ],
      [
        Problem(
          "src/app/models/user/find.sql",
          1,
          "the type name 'UserConstraint' is the name of the constraint type of the generated module; write another type name in the 'returns' hint, for example 'returns: one UserConstraintRow', or rename the model folder",
        ),
      ],
    ),
    it("string_literal escapes quotes and backslashes", fn() {
      // Act
      let text = model.string_literal("a \"b\" \\c")

      // Assert
      text
      |> should
      |> be_equal("\"a \\\"b\\\" \\\\c\"")
      |> or_fail_with("Expected the escaped literal")
    }),
  ])
}

const count_module =
  "//// Generated by dream_model from src/app/models/user/*.sql. Do not edit.

import dream_errors.{type Error}
import dream_postgres/boot_check.{type QueryCheck, SchemaFingerprint, query_check}
import dream_postgres/codec.{int}
import dream_postgres/error.{type PostgresError}
import dream_postgres/pool.{type Connection}
import dream_postgres/query.{named, one, query}
import dream_postgres/row.{single}

/// The tables that the functions of this module read and write, the
/// types that they use, and the fingerprint of their schema when dream_model
/// generated the module. Give it to `boot_check.check_schema` when the
/// application starts, to stop with a clear message when the schema changed
/// after the generation.
pub const schema_fingerprint = SchemaFingerprint(
  module: \"app/models/user\",
  tables: [\"public.users\"],
  types: [],
  hash: \"abc\",
)

/// Generated from count.sql.
pub fn count(connection: Connection) -> Result(Int, Error(PostgresError)) {
  query(\"select count(*) as total from users\")
  |> named(\"user.count\")
  |> one(single(int), connection)
}

/// The check of each query of this module. Give the checks of every
/// model to `boot_check.verify_queries` when the application starts. It runs
/// no query. It stops with a message that names the query and the column
/// when a query no longer fits the schema.
pub fn queries() -> List(QueryCheck) {
  [
    query(\"select count(*) as total from users\")
    |> named(\"user.count\")
    |> query_check(single(int))
  ]
}
"

/// The text of the function `name` of a module, from its `fn` line to its
/// closing brace.
fn function_text(module: String, name: String) -> String {
  let start = case split_once(module, "pub fn " <> name <> "(") {
    Ok(#(_, rest)) -> "pub fn " <> name <> "(" <> rest
    Error(Nil) ->
      case split_once(module, "fn " <> name <> "(") {
        Ok(#(_, rest)) -> "fn " <> name <> "(" <> rest
        Error(Nil) -> ""
      }
  }
  case split_once(start, "\n}") {
    Ok(#(body, _)) -> body <> "\n}"
    Error(Nil) -> start
  }
}

/// The text of the type `name` of a module, from its `pub type` line to
/// its closing brace.
fn type_text(module: String, name: String) -> String {
  case split_once(module, "pub type " <> name <> " {") {
    Ok(#(_, rest)) ->
      case split_once(rest, "\n}") {
        Ok(#(body, _)) -> "pub type " <> name <> " {" <> body <> "\n}"
        Error(Nil) -> rest
      }
    Error(Nil) -> ""
  }
}

/// The last line of a function before its closing brace.
fn last_line_of(text: String) -> String {
  split(text, "\n")
  |> list.reverse
  |> list.drop(1)
  |> list.first
  |> result.unwrap("")
}

fn import_lines(text: String) -> List(String) {
  split(text, "\n")
  |> filter(starts_with(_, "import "))
}
