//// The databases of the generator tests: `dream_model_generator` holds the
//// schema of the end-to-end app (e2e/model_app/schema.sql) and a few more
//// objects for the refusals, and `dream_model_e2e` holds only the schema
//// of the end-to-end app.
////
//// `create` drops and creates both databases on a server, so each test
//// run starts from the same state.

import dream_postgres/error.{describe_error as describe_database_error}
import dream_postgres/query.{run_sql}
import fixtures/servers.{close, connect, database_name, default_database}
import gleam/result.{map_error, try}
import simplifile.{describe_error, read}

/// The database of the generator tests on each server, with the prefix of
/// `servers.database_name`.
pub fn database() -> String {
  database_name("dream_model_generator")
}

/// The database of the end-to-end app on each server, with the prefix of
/// `servers.database_name`.
pub fn e2e_database() -> String {
  database_name("dream_model_e2e")
}

/// The schema file of the end-to-end app.
pub const e2e_schema_path = "e2e/model_app/schema.sql"

/// The objects of the generator tests that the end-to-end app does not
/// have.
pub const extra_schema =
  "
create view user_emails as select id, email from users;
create view post_authors as select u.id, p.title from users u join posts p on p.user_id = u.id;
create table events (id int, kind text, note text, primary key (id, kind))
  partition by list (kind);
create table events_a partition of events for values in ('a');
create table logged (id int primary key, note text);
create table log (note text);
create rule log_insert as on insert to logged do also insert into log values (new.note);
create table quiet (a int);
create rule quiet_nothing as on insert to quiet do instead nothing;
create table spans (id int primary key, span interval, label text unique);
create table \"Odd Names\" (\"Mixed Case\" int primary key, \"type\" text);
create table reserved_names (connection int primary key, \"9lives\" int, decode int);
create table accounts (id int primary key, handle text constraint accounts_handle_key unique);
create table audits (id int primary key, handle text constraint accounts_handle_key check (handle <> ''));
create table badges (id int primary key, code text);
create unique index badges_code_index on badges (code);
create schema archive;
create table archive.badges (code text);
create index badges_code_index on archive.badges (code);
create table teams (id int constraint teams_id_key unique);
create table members (team_id int constraint teams_id_key references teams (id));
create domain team_code as text constraint teams_id_key check (value <> '');
create domain money_amount as numeric(12, 2);
create extension vector;
create extension cube;
create type archive.citext;
create type empty_enum as enum ();
create type bad_label as enum ('1st', 'second');
create type same_label as enum ('in progress', 'in_progress');
create type bad_field as (\"1x\" int);
create type decode_field as (decode int);
create type same_field as (\"aB\" int, a_b int);
create type vector_field as (embedding vector);
create type cube_field as (shape cube);
create type \"9types\" as enum ('a');
create domain mood_domain as mood;
create type nested_place as (place place, places place[]);
create type archive.mood as enum ('calm');
create type result as enum ('fine');
create type client as enum ('one');
create type spot as enum ('here');
create type spot_to_string as enum ('there');
create type kind as enum ('address', 'ok', 'plain');
create type nothing as ();
create table constraint_names (id int constraint \"9lives_key\" primary key, a text constraint \"ok\" unique, b text constraint \"violated\" unique, c text constraint \"a_b\" unique, d text constraint \"aB\" unique, e text constraint \"row\" unique);
create table embeddings (id int primary key, embedding vector(3), counts int4multirange);
create table shapes (id int primary key, shape cube);
create table prices (
  id int primary key,
  amount numeric(10, 2) not null,
  cost money_amount,
  history numeric[],
  tags text[] not null,
  labels text[]
);
"

/// Drops and creates both databases on the server of a version.
pub fn create(version: Int) -> Result(Nil, String) {
  use schema <- try(
    read(e2e_schema_path)
    |> map_error(describe_error),
  )
  use Nil <- try(recreate(version, database(), schema <> extra_schema))
  recreate(version, e2e_database(), schema)
}

/// Drops and creates one database and runs the schema in it.
pub fn recreate(
  version: Int,
  name: String,
  schema: String,
) -> Result(Nil, String) {
  let admin = connect(version, default_database)
  let created = {
    use _ <- try(run_sql(
      "drop database if exists " <> name <> " with (force)",
      admin,
    ))
    run_sql("create database " <> name, admin)
  }
  close(admin)
  use _ <- try(created |> map_error(describe_database_error))
  let connection = connect(version, name)
  let filled = run_sql(schema, connection)
  close(connection)
  filled
  |> map_error(describe_database_error)
}

/// Returns the URL of the generator database on the server of a version.
pub fn url(version: Int) -> String {
  servers.url(version, database())
}
