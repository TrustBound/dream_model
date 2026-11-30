-- returns: one TypedSample
select
  id, span, address, network, mac, mac8, location, boundary, segment, area,
  route, shape, ring, search, question, clock_zone, bits, flags, row_place,
  cash, lsn, xid, markup, json_path, letter, tree, tree_query, tree_text,
  during, big_during, amount_range, days, period, period_zone, floats, home,
  place, moods, invite, membership, ranges
from samples where id = $1
