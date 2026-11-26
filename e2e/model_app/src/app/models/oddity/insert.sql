-- returns: one
-- nullable elements: odds
insert into oddities (
  odd, odds, many, safe, span, small, network, pairs, spans, amounts, periods,
  float_spans
) values ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12)
returning id
