-- returns: one Oddity
select
  id, odd, odds, many, safe, span, home, small, network, pairs, spans, amounts,
  periods, float_spans, places
from oddities where id = $1
