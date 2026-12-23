//// Exercise the query generator through the app's SQL files. Check
//// the public signatures, codecs, fingerprints and source diagnostics.

import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/generator.{Outcome}
import fixtures/model_database.{url}
import fixtures/project.{
  type Problem, Problem, Project, generate_file, generate_model, get_problems,
  run_explanation,
}
import gleam/list.{append, filter}
import gleam/result
import gleam/string.{contains, inspect}

const folder = "src/app/models/user/"

pub fn tests(version: Int) -> TestSuite {
  describe("generated SQL queries", [
    success_tests(version),
    refusal_tests(version),
    parameter_tests(version),
    numeric_tests(version),
    element_hint_tests(version),
    nullable_element_tests(version),
    type_tests(version),
    text_tests(version),
  ])
}

fn problems(version: Int, file: String, sql: String) -> List(Problem) {
  get_problems([Project(version, "app/models/user", [#(file, sql)])])
}

fn generated_case(
  version: Int,
  title: String,
  file: String,
  sql: String,
  fragments: List(String),
) {
  it(title, fn() {
    // Arrange
    let app = Project(version, "app/models/user", [#(file, sql)])
    // Act
    let missing =
      generate_model(app)
      |> result.map(fn(text) {
        filter(fragments, fn(piece) { !contains(text, piece) })
      })
    // Assert
    missing
    |> should
    |> be_equal(Ok([]))
    |> or_fail_with(
      "Expected every fragment in the generated module for " <> file,
    )
  })
}

fn problem(file: String, line: Int, message: String) -> Problem {
  Problem(file: folder <> file, line:, message:)
}

fn success_tests(version: Int) {
  group("query signatures", [
    generated_case(
      version,
      "describes find.sql",
      "find.sql",
      "-- returns: one User\nselect id, email, nickname from users where id = $1\n",
      [
        "tables: [\"public.users\"]",
        "types: []",
        "User(id: Int, email: String, nickname: Option(String))",
        "pub fn find(\n  id: Int,\n  connection: Connection,\n) -> Result(User, Error(PostgresError))",
        "query(\"select id, email, nickname from users where id = $1\")",
        "named(\"user.find\")",
        "parameter(int, id)",
        "one(user_row(), connection)",
      ],
    ),
    generated_case(
      version,
      "describes create.sql with its unique constraint",
      "create.sql",
      "-- returns: one User\n-- unique: users_email_key\ninsert into users (email, nickname) values ($1, $2)\nreturning id, email, nickname",
      [
        "email: String,\n  nickname: Option(String),",
        "Some(\"users_email_key\") -> Some(UsersEmailKey)",
        "parameter(text, email)",
        "parameter(nullable(text), nickname)",
      ],
    ),
    generated_case(
      version,
      "takes a composite parameter and an array of one",
      "homes.sql",
      "-- returns: none\n-- params: home, places, id\nupdate samples\nset home = $1, place = ($2::place[])[1] where id = $3",
      [
        "type Address, type Place",
        "home: Option(Address),",
        "places: List(Place),",
        "id: Int,",
      ],
    ),
    generated_case(
      version,
      "takes a domain over a composite type and an array of it as its composite",
      "home.sql",
      "-- returns: one\n-- params: home, homes\nselect $1::home_address as home, $2::home_address[] as homes",
      [
        "home: Address,",
        "homes: List(Address),",
        "parameter(array(address_codec()), homes)",
      ],
    ),
    generated_case(
      version,
      "names the types of the fingerprint, also a type only in a cast",
      "moods.sql",
      "-- returns: one\n-- params: label, floats\nselect count(*) as total from users\nwhere 'happy'::mood = $1::text::mood and $2::float_range is not null\nand (select during from samples limit 1) is not null",
      ["types: [\"public.float_range\", \"public.mood\"]"],
    ),
    generated_case(
      version,
      "returns the only column of one with no type name",
      "count.sql",
      "-- returns: one\nselect count(*) as total from users",
      ["Result(Int, Error(PostgresError))", "one(single(int), connection)"],
    ),
    generated_case(
      version,
      "promises a hinted not-null column",
      "total.sql",
      "-- returns: one\n-- not null: total\nselect sum(id)::int as total from posts",
      ["Result(Int, Error(PostgresError))", "one(single(int), connection)"],
    ),
    generated_case(
      version,
      "returns none for a statement with no columns and no hint",
      "delete.sql",
      "delete from posts where id = $1",
      ["Result(Int, Error(PostgresError))", "affected(connection)"],
    ),
    generated_case(
      version,
      "accepts returns none for a statement with no columns",
      "delete.sql",
      "-- returns: none\ndelete from posts where id = $1",
      ["Result(Int, Error(PostgresError))", "affected(connection)"],
    ),
    generated_case(
      version,
      "returns many of the model type with no hint",
      "list.sql",
      "\n-- a comment\n\nselect id, email, nickname from users",
      [
        "Result(List(User), Error(PostgresError))",
        "User(id: Int, email: String, nickname: Option(String))",
        "query(\"select id, email, nickname from users\")",
      ],
    ),
    generated_case(
      version,
      "returns the model type for many columns and no type name",
      "list.sql",
      "-- returns: many\nselect id, email, nickname from users",
      [
        "Result(List(User), Error(PostgresError))",
        "User(id: Int, email: String, nickname: Option(String))",
      ],
    ),
    generated_case(
      version,
      "maps a unique constraint of a partitioned table and its partitions",
      "add_event.sql",
      "-- unique: events_pkey\ninsert into events values ($1, $2, $3)",
      [
        "Some(\"events_pkey\") -> Some(EventsPkey)",
        "Some(\"events_a_pkey\") -> Some(EventsAPkey)",
      ],
    ),
  ])
}

fn refusal_tests(version: Int) {
  let cases = [
    #("refuses a malformed hint", "find.sql", "-- returns: all\nselect 1", [
      problem(
        "find.sql",
        1,
        "'all' is not a returns form; write one, maybe, many or none",
      ),
    ]),
    #("refuses a file name that is not a Gleam name", "2fast.sql", "select 1", [
      problem(
        "2fast.sql",
        1,
        "the file name does not give a Gleam function name; name the file in snake case, for example find_by_email.sql",
      ),
    ]),
    #(
      "gives the error of PostgreSQL at its line",
      "list.sql",
      "-- returns: many\nselect id,\n  nope\nfrom users",
      [
        problem(
          "list.sql",
          3,
          "PostgreSQL refused the statement: column \"nope\" does not exist",
        ),
      ],
    ),
    #(
      "gives a refused NULL hint at its line",
      "list.sql",
      "-- returns: many\n-- not null: email\nselect email from users",
      [
        problem(
          "list.sql",
          2,
          "hint 'not null: email' names a table column; the schema decides it (NOT NULL in schema)",
        ),
      ],
    ),
    #(
      "gives another error of the analysis at the statement",
      "quiet.sql",
      "-- returns: none\ninsert into quiet values (1)",
      [
        problem(
          "quiet.sql",
          2,
          "rewriting gave 0 queries, and 0 of them return the result; dream_model needs exactly one (rules can cause this)",
        ),
      ],
    ),
    #(
      "refuses a column of an extension type that it does not know",
      "shapes.sql",
      "select shape from shapes",
      [
        problem(
          "shapes.sql",
          1,
          "the column 'shape' has the PostgreSQL type cube of the extension cube, which dream_model does not support; cast it in the SQL to a supported type, for example shape::text",
        ),
      ],
    ),
    #(
      "refuses a parameter of an extension type that it does not know",
      "shapes.sql",
      "-- returns: many\nselect id from shapes\nwhere shape = $1",
      [
        problem(
          "shapes.sql",
          3,
          "the parameter $1 has the PostgreSQL type cube of the extension cube, which dream_model does not support; cast it in the SQL from a supported type, for example $1::text::cube",
        ),
      ],
    ),
    #(
      "refuses an anonymous record, a pseudo-type",
      "pair.sql",
      "-- returns: one\nselect row(1, 'a') as pair",
      [
        problem(
          "pair.sql",
          2,
          "the column 'pair' is an anonymous record (the PostgreSQL type record): it has no field names and no fixed field types, so it has no Gleam type; select each field as its own column, or cast the row to a composite type, for example pair::my_type",
        ),
      ],
    ),
    #(
      "refuses returns none for a statement with columns",
      "list.sql",
      "-- returns: none\nselect id, email from users",
      [
        problem(
          "list.sql",
          1,
          "'returns: none', and the statement returns the columns id, email; remove the columns or write another returns form",
        ),
      ],
    ),
    #(
      "refuses returns one for a statement with no columns",
      "delete.sql",
      "-- returns: one\ndelete from posts where id = $1",
      [
        problem(
          "delete.sql",
          1,
          "'returns: one' needs result columns, and the statement returns none; write 'returns: none'",
        ),
      ],
    ),
    #(
      "refuses a column with no Gleam name",
      "odd.sql",
      "select 1 as \"2x\", 2 as b",
      [
        problem(
          "odd.sql",
          1,
          "result column 1 ('2x') has no Gleam name; name it with AS in the SQL, for example AS total",
        ),
      ],
    ),
    #(
      "refuses two columns with one field name",
      "odd.sql",
      "-- returns: many\nselect 1, 2",
      [
        problem(
          "odd.sql",
          1,
          "two result columns give the field name 'column'; rename one with AS in the SQL",
        ),
      ],
    ),
    #(
      "refuses a composite column with the name of a module of the generated code",
      "odd.sql",
      "select null::address as codec, 2 as b",
      [
        problem(
          "odd.sql",
          1,
          "the result column 'codec' gives the field name 'codec', which is the name of a module that the generated code uses, and the column is a composite type; rename it with AS in the SQL",
        ),
      ],
    ),
    #(
      "refuses a unique hint on a statement that writes no table",
      "list.sql",
      "-- returns: many\n-- unique: users_email_key\nselect id from users",
      [
        problem(
          "list.sql",
          2,
          "the statement writes no table, so no unique constraint can fail; remove the hint",
        ),
      ],
    ),
    #(
      "refuses a unique hint that names no unique constraint",
      "rename.sql",
      "-- unique: users_nickname_key\nupdate users set nickname = $1",
      [
        problem(
          "rename.sql",
          1,
          "'users_nickname_key' is not a unique constraint, a primary key or a unique index of public.users",
        ),
      ],
    ),
    #(
      "refuses a unique hint whose name a check constraint of another table has",
      "create.sql",
      "-- unique: accounts_handle_key\ninsert into accounts (id, handle) values ($1, $2)",
      [
        problem(
          "create.sql",
          1,
          "the name 'accounts_handle_key' belongs to the unique index public.accounts_handle_key on public.accounts, and also to the check constraint accounts_handle_key on public.audits; PostgreSQL names a violation only by the name of its constraint, so a violation of the other object would give this Conflict; rename one of them",
        ),
      ],
    ),
    #(
      "refuses a unique hint whose name an index of another schema has",
      "create.sql",
      "-- unique: badges_code_index\ninsert into badges (id, code) values ($1, $2)",
      [
        problem(
          "create.sql",
          1,
          "the name 'badges_code_index' belongs to the unique index public.badges_code_index on public.badges, and also to the index archive.badges_code_index on archive.badges; PostgreSQL names a violation only by the name of its constraint, so a violation of the other object would give this Conflict; rename one of them",
        ),
      ],
    ),
    #(
      "refuses a unique hint whose name a foreign key and a domain constraint have",
      "create.sql",
      "-- unique: teams_id_key\ninsert into teams (id) values ($1)",
      [
        problem(
          "create.sql",
          1,
          "the name 'teams_id_key' belongs to the unique index public.teams_id_key on public.teams, and also to the check constraint teams_id_key on the domain public.team_code and the foreign key teams_id_key on public.members; PostgreSQL names a violation only by the name of its constraint, so a violation of the other object would give this Conflict; rename one of them",
        ),
      ],
    ),
  ]
  group(
    "analyze refusals",
    list.map(cases, fn(example) {
      let #(title, file, sql, expected) = example
      it(title, fn() {
        // Act
        let found = problems(version, file, sql)

        // Assert
        found
        |> should
        |> be_equal(expected)
        |> or_fail_with("Expected " <> inspect(expected))
      })
    }),
  )
}

fn parameter_tests(version: Int) {
  let refusals = [
    #(
      "refuses a params hint with too few names",
      "-- params: a\nselect id from users where id = $1 and email = $2",
      [
        problem(
          "find.sql",
          1,
          "the 'params' hint names 1 parameters, and the statement has 2; name every parameter, in order",
        ),
      ],
    ),
    #(
      "refuses a params name that is not a Gleam name",
      "-- params: userId\nselect id from users where id = $1",
      [
        problem(
          "find.sql",
          1,
          "'userId' is not a Gleam name; write the parameter names in snake case, for example user_id",
        ),
      ],
    ),
    #(
      "refuses a params name that the function uses",
      "-- params: connection\nselect id from users where id = $1",
      [
        problem(
          "find.sql",
          1,
          "the parameter name 'connection' is a name that the generated function uses itself: its connection; choose another name",
        ),
      ],
    ),
    #(
      "refuses a composite parameter with the name of a module of the generated code",
      "-- returns: none\n-- params: codec\nupdate samples set home = $1",
      [
        problem(
          "find.sql",
          3,
          "the parameter name 'codec' is the name of a module that the generated function uses, and the parameter is a composite type; choose another name with a '-- params:' hint",
        ),
      ],
    ),
    #(
      "refuses two params with one name",
      "-- params: a, a\nselect id from users where id = $1 and email = $2",
      [
        problem(
          "find.sql",
          1,
          "the parameters $1 and $2 would all be named 'a'; name every parameter, in order, with a line like '-- params: a, a'",
        ),
      ],
    ),
    #(
      "refuses a parameter with no column",
      "-- returns: none\nupdate users set nickname = $1\nwhere id = $2 and $3::int = 1",
      [
        problem(
          "find.sql",
          3,
          "the parameter $3 is not stored into or compared with a table column, so it has no name; name every parameter, in order, with a line like '-- params: nickname?, id, value_3'",
        ),
      ],
    ),
    #(
      "refuses a parameter with two columns",
      "select id from users where nickname = $1 or email = $1",
      [
        problem(
          "find.sql",
          1,
          "the parameter $1 is used with the columns nickname and email, so its name is not clear; name every parameter, in order, with a line like '-- params: value_1'",
        ),
      ],
    ),
    #(
      "refuses two parameters that get one name",
      "select id from users\nwhere id = $1 or id = $2",
      [
        problem(
          "find.sql",
          2,
          "the parameters $1 and $2 would all be named 'id'; name every parameter, in order, with a line like '-- params: id, id_2'",
        ),
      ],
    ),
    #(
      "refuses a parameter named after a reserved column",
      "select connection from reserved_names where connection = $1",
      [
        problem(
          "find.sql",
          1,
          "the parameter $1 would be named 'connection', which the generated function uses itself; name every parameter, in order, with a line like '-- params: connection'",
        ),
      ],
    ),
    #(
      "refuses a parameter whose column gives no Gleam name",
      "select connection from reserved_names where \"9lives\" = $1",
      [
        problem(
          "find.sql",
          1,
          "the column '9lives' of the parameter $1 gives no Gleam name; name every parameter, in order, with a line like '-- params: value_1'",
        ),
      ],
    ),
  ]
  group(
    "parameter names",
    append(
      [
        generated_case(
          version,
          "names the parameters with the params hint",
          "search.sql",
          "-- returns: many User\n-- params: pattern, nickname?\nselect id, email, nickname from users\nwhere email like $1 and ($2::text is null or nickname = $2)",
          ["pattern: String,\n  nickname: Option(String),"],
        ),
        generated_case(
          version,
          "gives a keyword column name an underscore",
          "odd.sql",
          "-- returns: none\nupdate \"Odd Names\" set \"type\" = $1",
          ["type_: Option(String),", "parameter(nullable(text), type_)"],
        ),
      ],
      list.map(refusals, fn(example) {
        let #(title, sql, expected) = example
        it(title, fn() {
          // Act
          let found = problems(version, "find.sql", sql)

          // Assert
          found
          |> should
          |> be_equal(expected)
          |> or_fail_with("Expected " <> inspect(expected))
        })
      }),
    ),
  )
}

fn numeric_tests(version: Int) {
  group("numeric", [
    generated_case(
      version,
      "types a numeric column as an exact String",
      "amount.sql",
      "-- returns: one\nselect amount from prices where id = $1",
      [
        "Result(String, Error(PostgresError))",
        "one(single(numeric), connection)",
      ],
    ),
    generated_case(
      version,
      "types a domain over numeric as numeric",
      "cost.sql",
      "-- returns: one\nselect cost from prices where id = $1",
      [
        "Result(Option(String), Error(PostgresError))",
        "one(single(nullable(numeric)), connection)",
      ],
    ),
    generated_case(
      version,
      "types a numeric parameter as numeric",
      "cheaper.sql",
      "select id from prices where amount < $1",
      ["amount: String,", "parameter(numeric, amount)"],
    ),
    generated_case(
      version,
      "takes a numeric[] parameter as a list of exact texts",
      "history.sql",
      "-- returns: none\nupdate prices\nset history = $1\nwhere id = $2",
      [
        "history: Option(List(String)),",
        "parameter(nullable(array(numeric)), history)",
        "parameter(int, id)",
      ],
    ),
    generated_case(
      version,
      "takes a text[] parameter that the SQL casts to numeric[]",
      "history.sql",
      "-- returns: none\n-- params: history, id\nupdate prices set history = $1::text[]::numeric[] where id = $2",
      [
        "history: List(String),",
        "parameter(array(text), history)",
        "parameter(int, id)",
      ],
    ),
  ])
}

fn element_hint_tests(version: Int) {
  let refusals = [
    #(
      "refuses a column that is not an array",
      "-- not null elements: amount\nselect id, amount from prices",
      [
        problem(
          "find.sql",
          1,
          "hint 'not null elements: amount' names a column that is not an array: its Gleam type is String; the hint is only for array columns",
        ),
      ],
    ),
    #(
      "refuses an unknown column",
      "-- returns: many\n-- not null elements: nothing\nselect id, tags from prices",
      [
        problem(
          "find.sql",
          2,
          "hint 'not null elements: nothing' names an unknown column; the result columns are id, tags",
        ),
      ],
    ),
    #(
      "refuses a table column that is not in the result",
      "-- not null elements: labels\nselect id, tags from prices",
      [
        problem(
          "find.sql",
          1,
          "hint 'not null elements: labels' names public.prices.labels, which is not in the result of the statement; return it, or remove it from the hint (the result columns are id, tags)",
        ),
      ],
    ),
    #(
      "refuses a name when the statement returns no columns",
      "-- not null elements: tags\ndelete from prices where id = $1",
      [
        problem(
          "find.sql",
          1,
          "hint 'not null elements: tags' names public.prices.tags, which is not in the result of the statement; return it, or remove it from the hint (the statement returns no columns)",
        ),
      ],
    ),
  ]
  group("not null elements", [
    generated_case(
      version,
      "promises the elements of a NOT NULL array column",
      "tags.sql",
      "-- returns: one\n-- not null elements: tags\nselect tags from prices where id = $1",
      [
        "Result(List(String), Error(PostgresError))",
        "one(single(array(text)), connection)",
      ],
    ),
    generated_case(
      version,
      "keeps a nullable array column optional",
      "labels.sql",
      "-- returns: one\n-- not null elements: labels\nselect labels from prices where id = $1",
      [
        "Result(Option(List(String)), Error(PostgresError))",
        "one(single(nullable(array(text))), connection)",
      ],
    ),
    generated_case(
      version,
      "leaves the other array columns alone",
      "both.sql",
      "-- returns: one Price\n-- not null elements: tags\nselect tags, labels from prices where id = $1",
      [
        "Price(tags: List(String), labels: Option(List(Option(String))))",
        "use tags <- column(array(text))",
        "use labels <- column(nullable(array(nullable(text))))",
      ],
    ),
    ..list.map(refusals, fn(example) {
      let #(title, sql, expected) = example
      it(title, fn() {
        // Act
        let found = problems(version, "find.sql", sql)

        // Assert
        found
        |> should
        |> be_equal(expected)
        |> or_fail_with("Expected " <> inspect(expected))
      })
    })
  ])
}

fn text_tests(version: Int) {
  group("source locations", [
    it("prints the file, statement line and database error", fn() {
      // Arrange
      let app =
        Project(version, "app/models/user", [
          #("a.sql", "-- a\n\n  -- b\nselect nope from users\n-- c\n\n"),
        ])
      // Act
      let report = run_explanation(app, url(version))
      // Assert
      report
      |> should
      |> be_equal(Outcome(
        1,
        "src/app/models/user/a.sql:4: PostgreSQL refused the statement: column \"nope\" does not exist\ndream_model wrote nothing: 1 problem(s).\n",
      ))
      |> or_fail_with("Expected the original statement on line 4")
    }),
    generated_case(
      version,
      "gives the query function the snake case name of the file",
      "findByEmail.sql",
      "select id from users",
      ["pub fn find_by_email("],
    ),
    generated_case(
      version,
      "preserves statement comments and omits the header",
      "lookup.sql",
      "-- a\n\n  -- b\nselect 1 as id\n-- c\n\n",
      ["\"select 1 as id\n-- c\""],
    ),
  ])
}

fn nullable_element_tests(version: Int) {
  let refusals = [
    #(
      "refuses a parameter that is not an array",
      "-- returns: none\n-- params: id\n-- nullable elements: id\ndelete from prices where id = $1",
      [
        problem(
          "find.sql",
          3,
          "hint 'nullable elements: id' names a parameter that is not an array: its Gleam type is Int; the hint is only for array parameters",
        ),
      ],
    ),
    #(
      "refuses an unknown parameter",
      "-- returns: none\n-- params: id\n-- nullable elements: tags\ndelete from prices where id = $1",
      [
        problem(
          "find.sql",
          3,
          "hint 'nullable elements: tags' names an unknown parameter; the parameters are id",
        ),
      ],
    ),
    #(
      "refuses a name when the statement has no parameters",
      "-- returns: none\n-- nullable elements: tags\ndelete from prices",
      [
        problem(
          "find.sql",
          2,
          "hint 'nullable elements: tags' names a parameter, and the statement has no parameters",
        ),
      ],
    ),
  ]
  group("nullable elements", [
    generated_case(
      version,
      "takes an array parameter as a list of plain values by default",
      "tags.sql",
      "-- returns: none\n-- params: tags, id\nupdate prices set tags = $1 where id = $2",
      [
        "tags: List(String),",
        "parameter(array(text), tags)",
        "parameter(int, id)",
      ],
    ),
    generated_case(
      version,
      "lets the elements of a hinted array parameter be NULL",
      "tags.sql",
      "-- returns: none\n-- params: tags, id\n-- nullable elements: tags\nupdate prices set tags = $1 where id = $2",
      [
        "tags: List(Option(String)),",
        "parameter(array(nullable(text)), tags)",
        "parameter(int, id)",
      ],
    ),
    ..list.map(refusals, fn(example) {
      let #(name, sql, expected) = example
      it(name, fn() {
        // Act
        let found = problems(version, "find.sql", sql)

        // Assert
        found
        |> should
        |> be_equal(expected)
        |> or_fail_with("Expected the refusal of the hint")
      })
    })
  ])
}

fn type_tests(version: Int) {
  group("types", [
    generated_case(
      version,
      "types an enum column as its generated type",
      "feeling.sql",
      "-- returns: one\nselect feeling from samples where id = $1",
      [
        "Result(Option(Mood), Error(PostgresError))",
        "one(single(nullable(mood_codec())), connection)",
      ],
    ),
    generated_case(
      version,
      "types a range parameter as a range of its subtype",
      "during.sql",
      "-- returns: none\n-- params: during, id\nupdate samples set during = $1 where id = $2",
      [
        "during: Option(Range(Int)),",
        "parameter(nullable(range(int)), during)",
        "parameter(int, id)",
      ],
    ),

    it("emits both mood values in the type module", fn() {
      // Arrange
      let app =
        Project(version, "app/models/user", [
          #(
            "feeling.sql",
            "-- returns: one\nselect feeling from samples where id = $1",
          ),
        ])
      // Act
      let definition =
        generate_file([app], "app/models/database_types.gleam")
        |> result.map(contains(
          _,
          "pub type Mood {\n  /// The PostgreSQL label \"happy\".\n  Happy\n  /// The PostgreSQL label \"sad\".\n  Sad\n}",
        ))
      // Assert
      definition
      |> should
      |> be_equal(Ok(True))
      |> or_fail_with("Expected the two public enum values")
    }),
  ])
}
