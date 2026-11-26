-- returns: one
-- The column home has the domain home_address over address. dream_postgres
-- sends a composite value only with the composite type, so the parameter
-- is cast to address.
-- nullable elements: odds
insert into oddities (
  odd, odds, many, safe, span, small, network, pairs, spans, amounts, periods,
  float_spans, home, places
) values ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12, $13::address,
  $14)
returning id
