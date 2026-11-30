-- 5.24.3: a stored GoTrue session with created_at in the future (or missing)
-- must not block a live login forever. Logout can release the claimed row.
-- Does not weaken single-device: a strictly older live JWT still cannot take over.

BEGIN;

CREATE OR REPLACE FUNCTION public.claim_active_auth_session()
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid;
  v_sid uuid;
  v_stored uuid;
  v_live_user uuid;
  v_live_created timestamptz;
  v_live_not_after timestamptz;
  v_stored_user uuid;
  v_stored_created timestamptz;
  v_stored_not_after timestamptz;
  v_now timestamptz := clock_timestamp();
BEGIN
  IF public.auth_session_role() = 'service_role' THEN
    RETURN 'allowed';
  END IF;

  BEGIN
    v_uid := auth.uid();
  EXCEPTION WHEN others THEN
    RETURN 'unknown';
  END;
  IF v_uid IS NULL THEN
    RETURN 'denied';
  END IF;

  BEGIN
    v_sid := public.auth_session_read_jwt_sid();
  EXCEPTION WHEN others THEN
    RETURN 'unknown';
  END;
  IF v_sid IS NULL THEN
    RETURN 'unknown';
  END IF;

  BEGIN
    SELECT s.user_id, s.created_at, s.not_after
      INTO v_live_user, v_live_created, v_live_not_after
    FROM auth.sessions s
    WHERE s.id = v_sid;
  EXCEPTION WHEN undefined_table THEN
    RETURN 'unknown';
  WHEN others THEN
    RETURN 'unknown';
  END;
  IF v_live_user IS NULL OR v_live_user IS DISTINCT FROM v_uid THEN
    RETURN 'denied';
  END IF;
  IF v_live_not_after IS NOT NULL AND v_live_not_after <= v_now THEN
    RETURN 'denied';
  END IF;
  IF v_live_created IS NULL THEN
    RETURN 'denied';
  END IF;

  INSERT INTO public.user_active_sessions (user_id, device_id, auth_session_id, last_seen_at, updated_at)
  VALUES (v_uid, 'auth-session', NULL, now(), now())
  ON CONFLICT (user_id) DO UPDATE
    SET last_seen_at = now();

  SELECT u.auth_session_id INTO v_stored
  FROM public.user_active_sessions u
  WHERE u.user_id = v_uid
  FOR UPDATE;

  IF v_stored IS NOT NULL AND v_stored IS DISTINCT FROM v_sid THEN
    v_stored_user := NULL;
    BEGIN
      SELECT s.user_id, s.created_at, s.not_after
        INTO v_stored_user, v_stored_created, v_stored_not_after
      FROM auth.sessions s
      WHERE s.id = v_stored;
    EXCEPTION WHEN others THEN
      RETURN 'unknown';
    END;
    IF v_stored_user IS NOT NULL
       AND v_stored_user = v_uid
       AND (v_stored_not_after IS NULL OR v_stored_not_after > v_now)
       AND v_stored_created IS NOT NULL
       AND v_stored_created <= v_now THEN
      IF v_live_created <= v_stored_created THEN
        RETURN 'denied';
      END IF;
    END IF;
  END IF;

  UPDATE public.user_active_sessions
  SET auth_session_id = v_sid,
      last_seen_at = now(),
      updated_at = now()
  WHERE user_id = v_uid;

  RETURN 'allowed';
END;
$$;

CREATE OR REPLACE FUNCTION public.release_active_auth_session()
RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid;
  v_sid uuid;
  v_stored uuid;
BEGIN
  IF public.auth_session_role() = 'service_role' THEN
    RETURN 'allowed';
  END IF;
  BEGIN
    v_uid := auth.uid();
    v_sid := public.auth_session_read_jwt_sid();
  EXCEPTION WHEN others THEN
    RETURN 'unknown';
  END;
  IF v_uid IS NULL THEN
    RETURN 'denied';
  END IF;
  IF v_sid IS NULL THEN
    RETURN 'unknown';
  END IF;

  SELECT u.auth_session_id INTO v_stored
  FROM public.user_active_sessions u
  WHERE u.user_id = v_uid
  FOR UPDATE;

  IF v_stored IS NULL OR v_stored = v_sid THEN
    UPDATE public.user_active_sessions
    SET auth_session_id = NULL, updated_at = now()
    WHERE user_id = v_uid;
    RETURN 'allowed';
  END IF;
  RETURN 'denied';
END;
$$;

REVOKE ALL ON FUNCTION public.claim_active_auth_session() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.release_active_auth_session() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.claim_active_auth_session() TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.release_active_auth_session() TO authenticated, service_role;

COMMIT;
