insert into users (id, email) values ($1, $2)
returning old.email as prior_email, new.email as current_email
