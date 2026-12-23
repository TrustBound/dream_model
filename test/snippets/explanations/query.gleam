import dream_model/explanation.{load_explanation, start_session, stop_session}
import gleam/result.{map, try}

pub fn explain_posts(database_url) {
  use session <- try(start_session(database_url))
  let found =
    load_explanation(
      "select u.email, p.title from users u left join posts p on p.user_id = u.id",
      session,
    )
  stop_session(session)
  map(found, fn(pair) { pair.0.columns })
}
