SELECT u.email, u.nickname, p.title
FROM users u
LEFT JOIN posts p ON p.user_id = u.id;
