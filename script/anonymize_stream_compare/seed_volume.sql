-- Synthetic, production-shaped rows: volume for the comparison (posts with ~25
-- tags each, their versions, large generation documents). No real value anywhere.
-- -v posts=N -v gens=N size it; the defaults are what run.sh uses.
\set ON_ERROR_STOP on
\if :{?posts}
\else
\set posts 300
\endif
\if :{?gens}
\else
\set gens 60
\endif
SET session_replication_role = replica;
INSERT INTO users (id, created_at, updated_at, name, level, post_upload_count, post_update_count, note_update_count, favorite_count,
  comment_threshold, default_image_size, time_zone, bcrypt_password_hash, per_page, bit_prefs, unread_dmail_count, theme, upload_points)
VALUES (900001, now(), now(), 'member_one', 20, 0, 0, 0, 0, -8, 'large', 'UTC', 'x', 20, 0, 0, 0, 1000);
INSERT INTO tags (name, category, post_count, created_at, updated_at, words)
SELECT 'tag_word_' || g || CASE WHEN g % 7 = 0 THEN '_(series)' ELSE '' END, g % 5, 10, now(), now(), '{}'
  FROM generate_series(1, 5000) g;
INSERT INTO posts (created_at, updated_at, md5, uploader_id, file_ext, file_size, image_width, image_height,
                   source_created_at, source_created_at_precision, tag_string, source, rating)
SELECT now(), now(), md5('p' || g), 900001, 'png', 1, 1, 1, now(), 'day',
       (SELECT string_agg(t, ' ' ORDER BY t COLLATE "C") FROM (SELECT DISTINCT 'tag_word_' || n || CASE WHEN n % 7 = 0 THEN '_(series)' ELSE '' END AS t
                  FROM (SELECT 1 + (('x' || substr(md5(g || ':' || k), 1, 7))::bit(28)::int % 5000) AS n FROM generate_series(1, 25) k) h) z),
       'https://art.example/works/' || g, 's'
  FROM generate_series(1, :posts) g;
INSERT INTO post_versions (updated_at, post_id, tags, added_tags, removed_tags, source, rating, version)
SELECT now(), p.id, p.tag_string, string_to_array(p.tag_string, ' '), '{}', p.source, 's', 1 FROM posts p;
INSERT INTO fourier_generation_metadata (md5, source, fields, created_at, updated_at)
SELECT md5('p' || g), 'png',
       jsonb_build_object('png:parameters', repeat('masterpiece, best quality, ', 40 + g % 50),
                          'png:workflow', repeat('{"class_type": "KSampler", "inputs": {"seed": ' || g || '}}, ', 200 + g % 300),
                          'exif:Software', 'Generator ' || (g % 9)),
       now(), now()
  FROM generate_series(1, :gens) g;
