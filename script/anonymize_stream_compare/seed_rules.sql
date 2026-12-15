-- Rows for every rewrite, drop and edge case of the two anonymizers. Synthetic.
-- Runs after seed_volume.sql (user 900001, tags tag_word_N, posts 1..N with
-- md5('p'||id), generation rows for posts 1..60). Non-ASCII test text is
-- written as escapes: committed files are ASCII-only.
\set ON_ERROR_STOP on
SET session_replication_role = replica;

INSERT INTO users (id, created_at, updated_at, name, level, post_upload_count, post_update_count, note_update_count, favorite_count,
  comment_threshold, default_image_size, time_zone, bcrypt_password_hash, per_page, bit_prefs, unread_dmail_count, theme, upload_points,
  is_deleted, matrix_id, favorite_tags, blacklisted_tags, custom_style, totp_secret, backup_codes, last_ip_addr) VALUES
 (70001, now(), now(), 'Alice_Real', 50, 0,0,0,0, -8, 'large', 'UTC', 'x', 20, 0, 0, 0, 10, false, '@Alice_Real:chat.example',
  E'41chan_alice_real -~ordpool:My_Pool fav:bob user:any user:!12 search:MyLabel search:all source:https://x.example/p?q=1 ai:41chan_carol unaliased:tag_word_5 rating:g 41chan_* \n second  line\r\n\ttabbed',
  E'41chan_bob  dog\n\nfavgroup:MyFav favgroup:none pool:series pool:nope', 'body{}', 'secret', '{1,2}', '10.0.0.1'),
 (70002, now(), now(), 'Bob', 20, 0,0,0,0, -8, 'large', 'UTC', 'x', 20, 0, 0, 0, 10, true, '@bob:other.example', NULL, '', NULL, NULL, NULL, NULL),
 (70003, now(), now(), 'user_70099', 20, 0,0,0,0, -8, 'large', 'UTC', 'x', 20, 0, 0, 0, 10, false, NULL, '', NULL, NULL, NULL, NULL, NULL),
 (70004, now(), now(), 'Sample', 10, 0,0,0,0, -8, 'large', 'UTC', 'x', 20, 0, 0, 0, 10, false, 'garbage-id', 'tag_word_9', NULL, NULL, NULL, NULL, NULL),
 (70005, now(), now(), 'Dave', 50, 0,0,0,0, -8, 'large', 'UTC', 'x', 20, 0, 0, 0, 10, false, NULL, NULL, NULL, NULL, NULL, NULL, NULL),
 (1, now(), now(), 'Staff_One', 50, 0,0,0,0, -8, 'large', 'UTC', 'x', 20, 0, 0, 0, 10, false, NULL, NULL, NULL, NULL, NULL, NULL, NULL);

INSERT INTO user_name_change_requests (id, user_id, original_name, desired_name, created_at, updated_at) VALUES
 (70101, 70001, 'OldAlice', 'Alice_Real', now(), now()), (70102, 70003, 'user_5', 'sample', now(), now());

INSERT INTO creator_galleries (id, slug, matrix_id, matrix_contact, title, bio, settings, default_audience, held_since, claim_code_digest, claim_code_expires_at, created_at, updated_at) VALUES
 (71001, 'carol', '@Carol:chat.example', '@carol:chat.example', 'Carol art', E'Bio of carol\twith a tab, \u00e9\u6f22\u5b57', '{"a": 1}', 'public', NULL, NULL, NULL, now(), now()),
 (71002, 'Dave', NULL, 'mail me', '', '', '{}', NULL, now(), 'digest', now(), now(), now()),
 (71003, 'erin', '@erin:far.example', '@someone_else:far.example', 'Erin', 'x', '{}', 'groups', NULL, NULL, NULL, now(), now()),
 (71004, 'gina', '@Gina:chat.example', '', 'G', 'y', '{}', 'private', NULL, NULL, NULL, now(), now());

INSERT INTO creator_groups (id, creator_gallery_id, name, created_at, updated_at) VALUES
 (71101, 71001, '41chan_carol_tier_2', now(), now()), (71102, 71001, '41chan_carol_friends', now(), now()),
 (71103, 71003, '41chan_erin_tier_1', now(), now()), (71104, 71001, 'plain group', now(), now()),
 (71105, 71004, '41chan_gina_tier_3', now(), now());

INSERT INTO character_claims (id, creator_gallery_id, tag_name, status, note, creator_slug, created_at, updated_at) VALUES
 (71201, 71001, 'hero_(carol)', 'pending', 'please', NULL, now(), now()),
 (71202, NULL, 'villain_frank_(frank)', 'held', '', 'Frank', now(), now());
INSERT INTO artist_claims (id, artist_id, creator_gallery_id, tag_name, note, created_at, updated_at) VALUES
 (71301, 73401, 71001, '41chan_carol', 'mine', now(), now()), (71302, 73402, 71001, 'tag_word_1', '', now(), now());
INSERT INTO creator_tag_releases (id, tag_name, updater_id, note, created_at, updated_at) VALUES (71351, '41chan_carol', 1, 'gone', now(), now());
INSERT INTO tag_grants (id, user_id, tag, ability, created_at, updated_at) VALUES (71361, 70001, '41chan_alice_real', 'edit', now(), now());
INSERT INTO landing_categories (id, key, label, kind, tags, created_at, updated_at) VALUES
 (71401, 'k1', 'Alice_Real picks', 'tags', '{41chan_carol,"tag with space",NULL,tag_word_1,"q\"uote"}', now(), now()),
 (71402, 'k2', 'Best of week', 'tags', '{}', now(), now());
INSERT INTO landing_settings (id, label, created_at, updated_at) VALUES (71451, 'carol corner', now(), now()), (71452, 'Plain', now(), now());

INSERT INTO fourier_post_creators (id, post_id, mxid, recorded_by, created_at, updated_at) VALUES
 (71501, 1, '@Carol:chat.example', 1, now(), now()), (71502, 2, '@carol:CHAT.EXAMPLE', 1, now(), now()), (71503, 3, 'garbage', 1, now(), now()),
 (71504, 4, '', 1, now(), now()), (71505, 5, '@new_person:chat.example', 1, now(), now());

INSERT INTO fourier_generation_metadata (id, md5, raw_md5, source, poster, fields, created_at, updated_at) VALUES
 (71601, md5('p290'), NULL, 'png', 'discord:123456789012345678',
  '{"png:parameters": "x", "Weird Key": "y", "another": {"n": 1.50, "arr": [1, "a", null, true]}, "exif:Model": 42, "B": "z", "a": "q", "png:Workflow": "w", "big": 1e3}', now(), now()),
 (71602, 'ffffffffffffffffffffffffffffffff', NULL, 'png', '@carol:chat.example', '{}', now(), now()),
 (71603, 'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee', md5('p291'), 'png', '@Carol:chat.example', '"not an object"', now(), now()),
 (71604, md5('p292'), 'dddddddddddddddddddddddddddddddd', 'png', NULL, '{"k": ""}', now(), now()),
 (71605, md5('p293'), NULL, 'png', 'discord:x1', '{"\u00fc": "\u00fcn\u00efcode"}', now(), now());

UPDATE posts SET room_ids = '{4}' WHERE id = 1;
UPDATE posts SET tag_string = '41chan_carol hero_(carol) secret_prompt_tag tag_word_3 banned_word villain_frank_(frank) 41chan_sample', source = 'https://boards.4chan.org/b/thread/1' WHERE id = 1;
UPDATE posts SET source = 'https://boards.4chan.org/b/x@y' WHERE id = 3;
UPDATE posts SET source = '   ' WHERE id = 4;
UPDATE posts SET source = 'mxc://chat.example/ZqKrWxvLmNbTyPfHgJdScAeQ' WHERE id = 5;
UPDATE posts SET source = '' WHERE id = 6;
UPDATE posts SET source = 'HTTPS://I.4CDN.ORG/x' WHERE id = 7;
UPDATE posts SET source = E'https://x.example/a\tb\\c\nd' WHERE id = 8;
UPDATE post_versions SET tags = '41chan_carol secret_prompt_tag tag_word_3  tag_word_4', added_tags = '{secret_prompt_tag,41chan_carol,"q,uote",NULL,"NULL",""}',
                         removed_tags = '{tag_word_3,banned_word}', source = 'mxc://chat.example/AbCdEfGhIjKlMnOpQrStUvWx' WHERE post_id = 1;
INSERT INTO post_versions (id, updated_at, post_id, tags, added_tags, removed_tags, source, rating, version)
VALUES (79001, now(), 2, 'secret_prompt_tag', '{secret_prompt_tag}', '{}', NULL, 's', 2);

INSERT INTO matrix_media (id, mxc, uploader, room_ids, snapshot_head, snapshot_at, created_at, updated_at) VALUES
 (71701, 'mxc://chat.example/AbCdEfGhIjKlMnOpQrStUvWx', '@Carol:chat.example', '{1,2}', 1, now(), now(), now()),
 (71702, 'mxc://chat.example/DmQwErTyUiOpAsDfGhJkLzXc', '@erin:far.example', '{3}', 1, now(), now(), now()),
 (71703, 'mxc://far.example/XyZxCvBnMqWeRtYuIoPaSdFg', '', '{}', 1, now(), now(), now());
INSERT INTO post_mxcs (id, post_id, mxc, source, created_at, updated_at) VALUES
 (71751, 5, 'mxc://chat.example/ZqKrWxvLmNbTyPfHgJdScAeQ', 'post_source', now(), now()), (71752, 2, 'mxc://far.example/XyZxCvBnMqWeRtYuIoPaSdFg', 'alias', now(), now());
INSERT INTO matrix_rooms (id, room_id, created_at, updated_at) VALUES
 (1, '!roomA:chat.example', now(), now()), (2, '!roomB:far.example', now(), now()), (3, '!dm:chat.example', now(), now()), (4, 'weird', now(), now()), (5, '!lonely:chat.example', now(), now());
INSERT INTO post_room_links (id, post_id, matrix_room_id, source, created_at, updated_at) VALUES
 (71801, 1, 1, 'lens', now(), now()), (71802, 2, 3, 'lens', now(), now()), (71803, 3, 4, 'lens', now(), now());
INSERT INTO matrix_placement_cursors (id, stream, "position", lap_started_at, created_at, updated_at) VALUES (71851, 'live', 5, now(), now(), now());

INSERT INTO tags (id, name, category, post_count, created_at, updated_at, words) VALUES
 (72001, '41chan_carol', 1, 3, now(), now(), '{41chan,carol}'), (72002, 'hero_(carol)', 4, 1, now(), now(), '{hero,carol}'),
 (72003, 'secret_prompt_tag', 0, 0, now(), now(), '{secret,prompt,tag}'), (72004, 'banned_word', 0, 2, now(), now(), '{banned,word}'),
 (72005, 'villain_frank_(frank)', 4, 1, now(), now(), '{}'), (72006, '41chan_alice_real', 1, 0, now(), now(), '{}'),
 (72007, 'general_(carol)', 0, 5, now(), now(), '{}'), (72008, '41chan_sample', 1, 1, now(), now(), '{}');
INSERT INTO tag_quarantines (id, tag_id, state, banished_at, flagged_at, note, created_at, updated_at) VALUES
 (72101, 72004, 'banished', now(), NULL, 'why it is banished', now(), now()), (72102, 1, 'flagged', NULL, now(), '', now(), now());
INSERT INTO tag_versions (id, tag_id, version, name, category, is_deprecated, created_at, updated_at) VALUES
 (72201, 72004, 1, 'banned_word', 0, false, now(), now()), (72202, 7, 1, 'tag_word_7', 0, false, now(), now());
INSERT INTO tag_aliases (id, antecedent_name, consequent_name, creator_id, reason, created_at, updated_at) VALUES
 (72301, '41chan_alice_real', 'tag_word_1', 1, 'because Alice_Real asked', now(), now()), (72302, 'a', 'b', 1, '', now(), now());
INSERT INTO tag_implications (id, antecedent_name, consequent_name, creator_id, reason, created_at, updated_at) VALUES
 (72351, 'hero_(carol)', '41chan_carol', 1, '', now(), now());
INSERT INTO fourier_tag_sources (id, post_id, tag, source, status, added_by, created_at, public) VALUES
 (72401, 1, 'secret_prompt_tag', 1, 0, 1, now(), false), (72402, 1, 'tag_word_3', 1, 0, 1, now(), false),
 (72403, 1, '41chan_carol', 1, 0, 1, now(), true), (72404, 2, 'banned_word', 1, 0, 1, now(), true),
 (72405, 2, 'secret_prompt_tag', 1, 0, 1, now(), false), (72406, 3, 'only_private_x', 1, 0, 1, now(), false),
 (72407, 3, 'shared_vocab', 1, 0, 1, now(), false), (72408, 4, 'shared_vocab', 1, 0, 1, now(), true);

INSERT INTO media_assets (id, md5, file_ext, file_size, image_width, image_height, file_key, pixel_hash, created_at, updated_at) VALUES
 (72501, md5('p294'), 'png', 1, 1, 1, 'k1', gen_random_uuid(), now(), now()),
 (72502, 'cccccccccccccccccccccccccccccccc', 'png', 1, 1, 1, 'k2', gen_random_uuid(), now(), now()),
 (72503, 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb', 'png', 1, 1, 1, 'k3', gen_random_uuid(), now(), now()),
 (72504, 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', 'png', 1, 1, 1, 'k4', gen_random_uuid(), now(), now());
INSERT INTO media_metadata (id, media_asset_id, metadata, created_at, updated_at) VALUES
 (72551, 72501, '{"File:ImageWidth": 1, "GPS:Lat": "x", "PNG:Parameters": "prompt", "PNG:Software": "NovelAI", "PNG:Description": "masterpiece, x", "Track1:ImageHeight": 2, "PNG:Title": "Other", "IFD0:Orientation": 1}', now(), now()),
 (72552, 72502, '{"GPS:Lat": "x"}', now(), now()),
 (72553, 72503, '"str"', now(), now()), (72554, 72504, '{"PNG:Software": "Photoshop", "PNG:Description": 5}', now(), now());
INSERT INTO ai_tags (media_asset_id, tag_id, score) VALUES (72501, 1, 1), (72502, 1, 1), (79999, 1, 1);
INSERT INTO post_replacements (id, post_id, creator_id, original_url, replacement_url, media_asset_id, old_media_asset_id, created_at, updated_at) VALUES
 (72601, 1, 1, 'https://x.example/a', 'https://boards.4chan.org/a', 72503, NULL, now(), now()),
 (72602, 2, 1, '', 'mxc://chat.example/RtYuIoPaSdFgHjKlZxCvBnMq', NULL, 72504, now(), now());
INSERT INTO uploads (id, source, uploader_id, referer_url, error, created_at, updated_at) VALUES
 (72701, 'https://x.example/u1', 70001, NULL, 'boom', now(), now()), (72702, 'https://x.example/u2', 70001, 'https://ref.example/', NULL, now(), now()),
 (72703, NULL, 70001, NULL, NULL, now(), now());
INSERT INTO upload_media_assets (id, upload_id, media_asset_id, source_url, error, page_url, user_id, created_at, updated_at) VALUES
 (72751, 72701, 72502, 'https://x.example/s', 'e', NULL, 70001, now(), now()), (72752, 72702, 72502, '', NULL, NULL, 70001, now(), now()),
 (72753, 72702, 72501, 'https://boards.4chan.org/s', 'e2', 'https://x.example/page', 70001, now(), now()),
 (72754, 72703, NULL, 'https://x', NULL, NULL, 70001, now(), now());

INSERT INTO saved_searches (id, user_id, query, labels, created_at, updated_at) VALUES
 (72801, 70001, E'fav:Alice_Real 41chan_bob\tpool:My_Pool search:MyLabel', '{MyLabel,NULL,other}', now(), now()),
 (72802, 70001, '', '{}', now(), now());
INSERT INTO pools (id, name, description, created_at, updated_at) VALUES
 (72901, 'My_Pool', 'about my pool', now(), now()), (72902, 'my_pool', '', now(), now());
INSERT INTO pool_versions (id, pool_id, name, description) VALUES (72951, 72901, 'My_Pool', 'd'), (72952, 72901, NULL, NULL);
INSERT INTO favorite_groups (id, name, creator_id, created_at, updated_at) VALUES (72981, 'MyFav', 70001, now(), now());

INSERT INTO mod_actions (id, creator_id, description, category, subject_type, subject_id, created_at, updated_at) VALUES
 (73001, 1, 'deleted post #5, reason: troll jail: Alice_Real tagged a deleted post 41chan_carol', 42, 'Post', 5, now(), now()),
 (73002, 1, 'deleted post #6, reason: spam from alice', 42, 'Post', 6, now(), now()),
 (73003, 1, 'jailed post #7, reason: troll jail: moderator Bob, from the post page', 1114, 'Post', 7, now(), now()),
 (73004, 1, 'jailed post #8, reason: troll jail: an unknown account deleted a post tagged hero_(carol)', 1114, 'Post', 8, now(), now()),
 (73005, 1, 'deleted post #9, reason: troll jail: just bad vibes', 42, NULL, NULL, now(), now()),
 (73006, 1, 'deleted post #10, reason: troll jail: alice_real is bad', 42, 'Post', 10, now(), now()),
 (73007, 1, 'user #70002 deleted, email bob@x.example', 2, 'User', 70002, now(), now()),
 (73008, 1, 'something', 9999, NULL, NULL, now(), now()),
 (73009, 1, E'deleted post #11, reason: troll jail: Carol banished a tag, from the review queue', 42, NULL, 11, now(), now());
INSERT INTO post_flags (id, post_id, creator_id, reason, created_at, updated_at) VALUES
 (73101, 1, 1, 'Unapproved in three days', now(), now()),
 (73102, 1, 1, 'Unapproved in three days after returning to moderation queue 2x', now(), now()),
 (73103, 1, 1, 'troll jail: Dave banished a tag, from the review queue', now(), now()),
 (73104, 1, 1, 'troll jail', now(), now()), (73105, 1, 1, 'some reason', now(), now()),
 (73106, 1, 1, 'troll jail: weird, Dave', now(), now()), (73107, 1, 1, 'troll jail: spam, banned_word', now(), now());
INSERT INTO forum_topics (id, creator_id, updater_id, title, created_at, updated_at) VALUES
 (73201, 1, 1, 'Retired tag aliases & implications', now(), now()), (73202, 1, 1, 'Alice talks', now(), now());
INSERT INTO forum_posts (id, topic_id, creator_id, updater_id, body, created_at, updated_at) VALUES
 (73251, 73201, 1, 1, '[bur:12] rest of body', now(), now()),
 (73252, 73202, 1, 1, E'normal body with \ttab and \\ backslash and a newline\nline2 \u00e9', now(), now());
INSERT INTO bulk_update_requests (id, user_id, script, tags, results, reason, created_at, updated_at) VALUES
 (73301, 70001, E'alias 41chan_alice_real -> tag_word_1\r\ncreate implication hero_(carol) -> 41chan_carol', '{41chan_alice_real,tag_word_1,hero_(carol),zzz,AAA}', '[{"x": 1}]', 'Alice asked', now(), now()),
 (73302, 70001, '', '{}', '[]', NULL, now(), now());
INSERT INTO artists (id, name, group_name, other_names, created_at, updated_at) VALUES
 (73401, '41chan_carol', 'some group', '{carol_alt}', now(), now()), (73402, 'plain_artist', '41chan_carol', '{}', now(), now()),
 (73403, 'z_artist', '', '{}', now(), now());
INSERT INTO artist_versions (id, artist_id, name, group_name, other_names, urls, updater_id, created_at, updated_at) VALUES
 (73451, 73401, '41chan_carol', 'g', '{x}', '{https://twitter.com/carol}', 1, now(), now());
INSERT INTO artist_urls (id, artist_id, url, created_at, updated_at) VALUES (73481, 73401, 'https://twitter.com/carol', now(), now());
INSERT INTO wiki_pages (id, title, body, other_names, created_at, updated_at) VALUES
 (73501, '41chan_carol', 'about carol', '{c}', now(), now()), (73502, 'hero_(carol)', '', '{}', now(), now());
INSERT INTO wiki_page_versions (id, wiki_page_id, updater_id, title, body, is_locked, other_names, created_at, updated_at) VALUES
 (73551, 73501, 1, '41chan_carol', 'old body', false, '{c}', now(), now());

INSERT INTO comments (id, post_id, creator_id, body, created_at, updated_at) VALUES (73601, 1, 70001, 'hi from Alice_Real', now(), now());
INSERT INTO dmails (id, owner_id, from_id, to_id, title, body, created_at, updated_at) VALUES (73651, 70001, 70001, 70002, 'hello', repeat('long ', 40), now(), now());
INSERT INTO notes (id, post_id, x, y, width, height, body, created_at, updated_at) VALUES (73701, 1, 0, 0, 1, 1, 'note', now(), now());
INSERT INTO note_versions (id, note_id, post_id, updater_id, x, y, width, height, body, created_at, updated_at) VALUES (73751, 73701, 1, 1, 0, 0, 1, 1, 'nv', now(), now());
INSERT INTO news_updates (id, message, creator_id, updater_id, created_at, updated_at) VALUES (73801, 'news!', 1, 1, now(), now());
INSERT INTO bans (id, user_id, reason, banner_id, duration, created_at, updated_at) VALUES (73851, 70002, 'being Bob', 1, '1 day', now(), now());
INSERT INTO user_feedback (id, user_id, creator_id, category, body, created_at, updated_at) VALUES (73901, 70002, 1, 'neutral', 'meh', now(), now());
INSERT INTO moderation_reports (id, model_type, model_id, creator_id, reason, created_at, updated_at) VALUES (73951, 'Comment', 73601, 1, 'rude', now(), now());
INSERT INTO post_appeals (id, post_id, creator_id, reason, created_at, updated_at) VALUES (74001, 1, 1, 'please', now(), now());
INSERT INTO post_disapprovals (id, user_id, post_id, reason, message, created_at, updated_at) VALUES (74051, 1, 1, 'poor_quality', 'bad crop', now(), now()), (74052, 1, 2, 'other', NULL, now(), now());
INSERT INTO email_addresses (id, user_id, address, normalized_address, is_verified, is_deliverable, created_at, updated_at) VALUES (74101, 70001, 'alice@x.example', 'alice@x.example', true, true, now(), now());
INSERT INTO creator_gallery_messages (id, creator_gallery_id, body, created_at, updated_at) VALUES (74151, 71001, 'welcome', now(), now());
INSERT INTO creator_gallery_presets (id, name, created_by_id, settings, created_at, updated_at) VALUES (74201, 'Carol preset', 1, '{"layout": "x"}', now(), now());
INSERT INTO creator_gallery_harmonics (id, creator_gallery_id, site, url, title, subtitle, staff_hidden_reason, created_at, updated_at) VALUES
 (74251, 71001, 'x', 'https://x.example/h', repeat('t', 48), repeat('s', 80), 'hidden because', now(), now()),
 (74252, 71001, 'x', 'https://x.example/h2', 'short', '', NULL, now(), now());
INSERT INTO creator_harmonic_removals (id, url, reason, removed_by_id, created_at, updated_at) VALUES (74301, 'https://x.example/r', 'spam', 1, now(), now());
INSERT INTO creator_join_requests (id, creator_group_id, user_id, note, created_at, updated_at) VALUES (74351, 71101, 70001, 'let me in', now(), now());
INSERT INTO creator_claim_requests (id, creator_gallery_id, note, created_at, updated_at) VALUES (74401, 71001, 'it is me', now(), now());
INSERT INTO artist_commentaries (id, post_id, original_title, original_description, translated_title, translated_description, created_at, updated_at) VALUES (74451, 1, 'ot', 'od', '', 'td', now(), now());
INSERT INTO artist_commentary_versions (id, post_id, updater_id, original_title, original_description, translated_title, translated_description, created_at, updated_at) VALUES (74501, 1, 1, 'ot', '', 'tt', 'td', now(), now());
INSERT INTO affiliate_programs (id, name, network, notes, created_at, updated_at) VALUES (74551, 'Prog', 'net', 'private note about Alice', now(), now()), (74552, 'P2', '', '', now(), now());
INSERT INTO modulation_settings (id, user_id, random_trails, created_at, updated_at) VALUES (74601, 70001, '{"t": [1, 2]}', now(), now());
INSERT INTO api_keys (id, user_id, key, name, created_at, updated_at) VALUES (74651, 70001, 'secretkey', 'k', now(), now());

-- Explicit ids above: move every owned sequence past its table's max so later inserts (the canaries) do not collide.
DO $seq$
DECLARE r record; m bigint;
BEGIN
  FOR r IN SELECT s.relname AS seq, t.relname AS tbl, a.attname AS col
             FROM pg_class s JOIN pg_depend d ON d.objid = s.oid AND d.deptype = 'a'
             JOIN pg_class t ON t.oid = d.refobjid JOIN pg_attribute a ON a.attrelid = t.oid AND a.attnum = d.refobjsubid
            WHERE s.relkind = 'S' AND s.relnamespace = 'public'::regnamespace LOOP
    EXECUTE format('SELECT max(%I) FROM public.%I', r.col, r.tbl) INTO m;
    IF m IS NOT NULL THEN PERFORM setval(format('public.%I', r.seq), m); END IF;
  END LOOP;
END
$seq$;
