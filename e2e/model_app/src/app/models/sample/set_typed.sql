-- returns: none
-- params: id, span, address, network, mac, mac8, location, boundary, segment, area, route, shape, ring, search, question, clock_zone, bits, flags, row_place, cash, lsn, xid, markup, json_path, letter, tree, tree_query, tree_text, during, big_during, amount_range, days, period, period_zone, floats, moods, invite, membership, ranges, home, place
-- nullable elements: moods
update samples set
  span = $2, address = $3, network = $4, mac = $5, mac8 = $6, location = $7,
  boundary = $8, segment = $9, area = $10, route = $11, shape = $12,
  ring = $13, search = $14, question = $15, clock_zone = $16, bits = $17,
  flags = $18, row_place = $19, cash = $20, lsn = $21, xid = $22,
  markup = $23, json_path = $24, letter = $25, tree = $26, tree_query = $27,
  tree_text = $28, during = $29, big_during = $30, amount_range = $31,
  days = $32, period = $33, period_zone = $34, floats = $35, moods = $36,
  invite = $37, membership = $38, ranges = $39, home = $40, place = $41
where id = $1
