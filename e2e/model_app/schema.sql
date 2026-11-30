-- The schema of the end-to-end app. The tests run it in a new database on
-- each PostgreSQL version before they generate the models.
create extension citext;
create extension ltree;
create extension hstore;

create type mood as enum ('happy', 'sad');

-- Two enums with the label owner: each gets the constructor with the type
-- name before it.
create type invite_role as enum ('owner', 'guest');
create type membership_role as enum ('owner', 'member');

create type address as (street text, city text, zip text);

-- A composite type with an enum, a composite type, an array, a geometric
-- type and a numeric in it.
create type place as (
  name text,
  home address,
  feeling mood,
  tags text[],
  spot point,
  amount numeric
);

create type float_range as range (subtype = float8);

create domain positive_int as int check (value > 0);

create table users (
  id bigserial primary key,
  email citext not null unique,
  nickname text,
  created_at timestamptz not null default now()
);

create table posts (
  id serial primary key,
  user_id bigint not null references users (id),
  title varchar(200) not null,
  body text,
  published boolean not null default false
);

create table samples (
  id serial primary key,
  small smallint,
  big bigint,
  object oid,
  real_number real,
  double_number double precision,
  amount numeric,
  label varchar(20),
  code char(3),
  short_name name,
  nickname citext,
  document json,
  binary_document jsonb,
  feeling mood,
  flag boolean,
  data bytea,
  identifier uuid,
  happened_at timestamp,
  happened_at_zone timestamptz,
  day date,
  clock time,
  tags text[],
  scores int[],
  rating positive_int,
  span interval,
  address inet,
  network cidr,
  mac macaddr,
  mac8 macaddr8,
  location point,
  boundary line,
  segment lseg,
  area box,
  route path,
  shape polygon,
  ring circle,
  search tsvector,
  question tsquery,
  clock_zone timetz,
  bits bit(3),
  flags varbit,
  row_place tid,
  cash money,
  lsn pg_lsn,
  xid xid8,
  markup xml,
  json_path jsonpath,
  letter "char",
  tree ltree,
  tree_query lquery,
  tree_text ltxtquery,
  during int4range,
  big_during int8range,
  amount_range numrange,
  days daterange,
  period tsrange,
  period_zone tstzrange,
  floats float_range,
  home address,
  place place,
  moods mood[],
  invite invite_role,
  membership membership_role,
  ranges int4range[]
);

create unique index samples_label_index on samples (label);

-- The odd values of the end-to-end tests.

-- Labels that are hard to name: a space, a quote, a letter that is not
-- ASCII, upper case, a dash, a Gleam keyword and a constructor of the
-- prelude.
create type odd_label as enum (
  'with space', 'it''s', 'naïve', 'UPPER', 'kebab-case', 'type', 'Ok'
);

-- An enum with 100 labels.
do $$ begin
  execute 'create type many_labels as enum ('
    || (select string_agg(quote_literal('label_' || n), ', ' order by n)
        from generate_series(1, 100) as n)
    || ')';
end $$;

create domain safe_mood as mood;
create domain short_span as interval check (value < interval '1 year');
create domain home_address as address;
create domain small_range as int4range check (upper(value) < 1000);
create domain local_network as inet;

create table oddities (
  id serial primary key,
  odd odd_label,
  odds odd_label[],
  many many_labels,
  safe safe_mood,
  span short_span,
  home home_address,
  small small_range,
  network local_network,
  pairs hstore,
  spans int4multirange,
  amounts nummultirange,
  periods tstzmultirange,
  float_spans float_multirange,
  places place[]
);
