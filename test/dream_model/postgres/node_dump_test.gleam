//// Model asks PostgreSQL to convert the reconstructed notice from the
//// database encoding. Verify the actual bytea parameter sent to PostgreSQL.

import dream_errors.{get_message}
import dream_test/matchers.{be_equal, or_fail_with, should}
import dream_test/suite.{type TestSuite}
import dream_test/unit.{describe, group, it}
import fixtures/fuzz_dump.{fuzz_dump}
import fixtures/pretty_format.{pretty_format}
import fixtures/statement.{receive_response}
import fixtures/tree_server.{ReplaceNotice}
import gleam/bit_array.{from_string}
import gleam/string.{repeat}

pub fn tests(version: Int) -> TestSuite {
  describe("SQL notice conversion", [
    fuzz_tests(version),
    joint_tests(version),
    name_tests(version),
    unreadable_tests(version),
  ])
}

fn fuzz_tests(version) {
  group("trees of the fuzzer that once took 13.5 GB", [
    it("reads back the tree of seed 202 exactly", fn() {
      // Arrange
      let dump = fuzz_dump(202)
      let output = pretty_format(dump)

      // Act
      let text = conversion(version, output)

      // Assert
      text
      |> should
      |> be_equal(Ok(dump))
      |> or_fail_with("Expected the tree of seed 202")
    }),
    it("reads back the tree of seed 303 exactly", fn() {
      // Arrange
      let dump = fuzz_dump(303)
      let output = pretty_format(dump)

      // Act
      let text = conversion(version, output)

      // Assert
      text
      |> should
      |> be_equal(Ok(dump))
      |> or_fail_with("Expected the tree of seed 303")
    }),
  ])
}

fn joint_tests(version) {
  group("names that end in ) or }", [
    it(
      "keeps the space after a name that ends in ) before the next field",
      fn() {
        // Arrange
        let dump = from_string("({ALIAS :aliasname a\\) :colnames (\"x\")})")
        let output = pretty_format(dump)

        // Act
        let text = conversion(version, output)

        // Assert
        text
        |> should
        |> be_equal(Ok(dump))
        |> or_fail_with("Expected the name a) and the field :colnames")
      },
    ),
    it("keeps a name that holds ):colnames as one name", fn() {
      // Arrange
      let dump =
        from_string("({ALIAS :aliasname a\\):colnames :colnames (\"x\")})")
      let output = pretty_format(dump)

      // Act
      let text = conversion(version, output)

      // Assert
      text
      |> should
      |> be_equal(Ok(dump))
      |> or_fail_with("Expected the name a):colnames")
    }),
    it("keeps a name that holds }:location before a NULL field", fn() {
      // Arrange
      let dump =
        from_string("({RESTARGET :name x\\}:location :indirection <> :val <>})")
      let output = pretty_format(dump)

      // Act
      let text = conversion(version, output)

      // Assert
      text
      |> should
      |> be_equal(Ok(dump))
      |> or_fail_with("Expected the name x}:location")
    }),
    it("keeps a name that holds ):x at the end of a node", fn() {
      // Arrange
      let dump = from_string("({NOTIFYSTMT :conditionname c :payload p\\):x})")
      let output = pretty_format(dump)

      // Act
      let text = conversion(version, output)

      // Assert
      text
      |> should
      |> be_equal(Ok(dump))
      |> or_fail_with("Expected the payload p):x")
    }),
    it("keeps a space after a name that ends in } before a node", fn() {
      // Arrange
      let dump =
        from_string("({TARGETENTRY :resname r\\} :expr {CONST :x 1} :y 2})")
      let output = pretty_format(dump)

      // Act
      let text = conversion(version, output)

      // Assert
      text
      |> should
      |> be_equal(Ok(dump))
      |> or_fail_with("Expected the name r} and the field :expr")
    }),
  ])
}

fn name_tests(version) {
  group("hostile names", [
    it("reads a name of 39 escaped parentheses, 78 bytes", fn() {
      // Arrange
      let dump =
        from_string(
          "({ALIAS :aliasname " <> repeat("\\)", 39) <> " :colnames <>})",
        )
      let output = pretty_format(dump)

      // Act
      let text = conversion(version, output)

      // Assert
      text
      |> should
      |> be_equal(Ok(dump))
      |> or_fail_with("Expected the name of 39 parentheses")
    }),
    it("reads 17 names of 38 parentheses in one list", fn() {
      // Arrange
      let name = "\"" <> repeat("\\)\\(", 19) <> "\""
      let dump =
        from_string(
          "({ALIAS :aliasname wide :colnames ("
          <> repeat(name <> " ", 16)
          <> name
          <> ")})",
        )
      let output = pretty_format(dump)

      // Act
      let text = conversion(version, output)

      // Assert
      text
      |> should
      |> be_equal(Ok(dump))
      |> or_fail_with("Expected the 17 names")
    }),
    it("reads a name with newlines and spaces", fn() {
      // Arrange
      let dump =
        from_string(
          "({ALIAS :aliasname a\\ \\\nb\\\n\\\n\\ c :colnames (\"\\\nd\\ \")})",
        )
      let output = pretty_format(dump)

      // Act
      let text = conversion(version, output)

      // Assert
      text
      |> should
      |> be_equal(Ok(dump))
      |> or_fail_with("Expected the names with their newlines")
    }),
    it("reads a name whose newline comes right before a brace", fn() {
      // Arrange
      let dump =
        from_string("({ALIAS :aliasname x\\\n\\{\\\n\\} :colnames <>})")
      let output = pretty_format(dump)

      // Act
      let text = conversion(version, output)

      // Assert
      text
      |> should
      |> be_equal(Ok(dump))
      |> or_fail_with("Expected the newlines and braces of the name")
    }),
    it("reads a name of 31 closing braces", fn() {
      // Arrange
      let dump =
        from_string(
          "({ALIAS :aliasname " <> repeat("\\}", 31) <> " :colnames <>})",
        )
      let output = pretty_format(dump)

      // Act
      let text = conversion(version, output)

      // Assert
      text
      |> should
      |> be_equal(Ok(dump))
      |> or_fail_with("Expected the name of 31 braces")
    }),
    it("reads a name of 31 opening braces", fn() {
      // Arrange
      let dump =
        from_string(
          "({ALIAS :aliasname " <> repeat("\\{", 31) <> " :colnames <>})",
        )
      let output = pretty_format(dump)

      // Act
      let text = conversion(version, output)

      // Assert
      text
      |> should
      |> be_equal(Ok(dump))
      |> or_fail_with("Expected the name of 31 braces")
    }),
    it("reads 30 nested nodes, deeper than the widest indent", fn() {
      // Arrange
      let dump =
        from_string(
          "("
          <> repeat("{QUERY :a 1 :subquery ", 30)
          <> "<>"
          <> repeat("}", 30)
          <> ")",
        )
      let output = pretty_format(dump)

      // Act
      let text = conversion(version, output)

      // Assert
      text
      |> should
      |> be_equal(Ok(dump))
      |> or_fail_with("Expected the 30 nested nodes")
    }),
    it("reads a name whose character a line end cuts in two", fn() {
      // Arrange
      let dump =
        from_string(
          "({ALIAS :aliasname a" <> repeat("é", 40) <> " :colnames <>})",
        )
      let output = pretty_format(dump)

      // Act
      let text = conversion(version, output)

      // Assert
      text
      |> should
      |> be_equal(Ok(dump))
      |> or_fail_with("Expected the name of 40 é")
    }),
    it("reads a tree that is one value", fn() {
      // Arrange
      let output = <<"23\n":utf8>>

      // Act
      let text = conversion(version, output)

      // Assert
      text
      |> should
      |> be_equal(Ok(<<"23":utf8>>))
      |> or_fail_with("Expected the value 23")
    }),
  ])
}

fn unreadable_tests(version) {
  group("lines that PostgreSQL does not write", [
    it("refuses a line with less than its indent", fn() {
      // Arrange
      let output = <<"(\n   {A\n:b 1\n   }\n)\n":utf8>>

      // Act
      let text = conversion(version, output)

      // Assert
      text
      |> should
      |> be_equal(Error(
        "cannot read PostgreSQL's analyzed query: its lines are not lines that PostgreSQL's pretty_format_node_dump writes",
      ))
      |> or_fail_with("Expected no reading")
    }),
    it("refuses lines with no newline at the end", fn() {
      // Arrange
      let output = <<"({QUERY":utf8>>

      // Act
      let text = conversion(version, output)

      // Assert
      text
      |> should
      |> be_equal(Error(
        "cannot read PostgreSQL's analyzed query: its lines are not lines that PostgreSQL's pretty_format_node_dump writes",
      ))
      |> or_fail_with("Expected no reading")
    }),
    it("refuses lines that end with an escaped newline", fn() {
      // Arrange
      let output = <<"(a\\\n":utf8>>

      // Act
      let text = conversion(version, output)

      // Assert
      text
      |> should
      |> be_equal(Error(
        "cannot read PostgreSQL's analyzed query: its lines are not lines that PostgreSQL's pretty_format_node_dump writes",
      ))
      |> or_fail_with("Expected no reading")
    }),
    it("refuses a closing brace with nothing open", fn() {
      // Arrange
      let output = <<"}\n":utf8>>

      // Act
      let text = conversion(version, output)

      // Assert
      text
      |> should
      |> be_equal(Error(
        "cannot read PostgreSQL's analyzed query: its lines are not lines that PostgreSQL's pretty_format_node_dump writes",
      ))
      |> or_fail_with("Expected no reading")
    }),
  ])
}

fn conversion(version: Int, output: BitArray) -> Result(BitArray, String) {
  let report =
    receive_response(version, "select 1 as id", ReplaceNotice(output))
  case report.conversion, report.result {
    <<>>, Error(problem) -> Error(get_message(problem))
    bytes, _ -> Ok(bytes)
  }
}
