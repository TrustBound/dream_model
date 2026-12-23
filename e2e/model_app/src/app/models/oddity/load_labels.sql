-- returns: many
-- not null: label
select label from unnest(enum_range(null::many_labels)) as label
