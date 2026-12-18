-- returns: many
-- not null: label
select label from unnest(enum_range(null::odd_label)) as label
