-- returns: one Composites
select
  row(null, null, null)::address as empty_home,
  null::address as no_home,
  array[row('a', null, 'z')::address, null] as homes,
  row(
    'cafe', row('Elm', null, null)::address, 'sad', '{}'::text[], point(0, 0),
    0.10
  )::place as place,
  array[]::place[] as no_places,
  row('x', null, null)::home_address as safe_home
