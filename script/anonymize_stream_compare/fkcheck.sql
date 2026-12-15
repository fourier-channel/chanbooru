-- Every foreign key the seed was loaded past (session_replication_role = replica), checked once.
\set ON_ERROR_STOP on
DO $fk$
DECLARE r record; n bigint; bad text := '';
BEGIN
  FOR r IN SELECT c.conname, c.conrelid::regclass AS t, c.confrelid::regclass AS ft,
                  (SELECT string_agg(format('%I', a.attname), ',' ORDER BY k.o) FROM unnest(c.conkey) WITH ORDINALITY k(n, o) JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = k.n) AS cols,
                  (SELECT string_agg(format('%I', a.attname), ',' ORDER BY k.o) FROM unnest(c.confkey) WITH ORDINALITY k(n, o) JOIN pg_attribute a ON a.attrelid = c.confrelid AND a.attnum = k.n) AS fcols
             FROM pg_constraint c WHERE c.contype = 'f' AND c.connamespace = 'public'::regnamespace LOOP
    EXECUTE format('SELECT count(*) FROM %s x WHERE (%s) IS NOT NULL AND NOT EXISTS (SELECT 1 FROM %s y WHERE (y.%s) = (x.%s))',
                   r.t, 'x.' || replace(r.cols, ',', ', x.'), r.ft, replace(r.fcols, ',', ', y.'), replace(r.cols, ',', ', x.')) INTO n;
    IF n > 0 THEN bad := bad || format(E'\n  %s.(%s) -> %s.(%s): %s rows', r.t, r.cols, r.ft, r.fcols, n); END IF;
  END LOOP;
  IF bad <> '' THEN RAISE EXCEPTION 'seed breaks foreign keys:%', bad; END IF;
END
$fk$;
