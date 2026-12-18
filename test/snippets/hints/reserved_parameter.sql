-- returns: many
-- params: connection
select email from users where id > $1
