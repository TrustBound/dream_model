-- returns: one
-- The column home has the domain home_address over address. The parameter
-- $13 has that domain, and takes an address.
-- nullable elements: odds
insert into oddities (
  odd, odds, many, safe, span, small, network, pairs, spans, amounts, periods,
  float_spans, home, places
) values ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13,
  $14)
returning id
