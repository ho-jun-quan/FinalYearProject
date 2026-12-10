-- Additive customer email verification support for Supabase Auth-backed users.
-- Existing accounts are classified as legacy, not as mailbox-verified.

ALTER TABLE public.users
  ADD COLUMN IF NOT EXISTS email_verification_state TEXT,
  ADD COLUMN IF NOT EXISTS account_state TEXT;

UPDATE public.users
SET
  email_verification_state = COALESCE(email_verification_state, 'legacy'),
  account_state = COALESCE(
    account_state,
    CASE WHEN status = 1 THEN 'active' ELSE 'inactive' END
  );

ALTER TABLE public.users
  ALTER COLUMN email_verification_state SET DEFAULT 'pending',
  ALTER COLUMN email_verification_state SET NOT NULL,
  ALTER COLUMN account_state SET DEFAULT 'pending_verification',
  ALTER COLUMN account_state SET NOT NULL;

CREATE INDEX IF NOT EXISTS users_email_lower_idx
  ON public.users (lower(email));

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'users_email_verification_state_check'
      AND conrelid = 'public.users'::regclass
  ) THEN
    ALTER TABLE public.users
      ADD CONSTRAINT users_email_verification_state_check
      CHECK (email_verification_state IN ('pending', 'verified', 'legacy'));
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'users_account_state_check'
      AND conrelid = 'public.users'::regclass
  ) THEN
    ALTER TABLE public.users
      ADD CONSTRAINT users_account_state_check
      CHECK (account_state IN ('pending_verification', 'active', 'suspended', 'inactive'));
  END IF;
END $$;

CREATE TABLE IF NOT EXISTS public.mobile_customer_verification_tokens (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES public.users("userID") ON DELETE CASCADE,
  email TEXT NOT NULL,
  token_hash CHAR(64) NOT NULL UNIQUE,
  purpose TEXT NOT NULL DEFAULT 'mobile_customer_activation'
    CHECK (purpose = 'mobile_customer_activation'),
  expires_at TIMESTAMPTZ NOT NULL,
  consumed_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS mobile_customer_verification_user_idx
  ON public.mobile_customer_verification_tokens (user_id, created_at DESC);

CREATE TABLE IF NOT EXISTS public.mobile_customer_verification_rate_limits (
  email_key_hash CHAR(64) PRIMARY KEY,
  window_started_at TIMESTAMPTZ NOT NULL,
  last_sent_at TIMESTAMPTZ NOT NULL,
  send_count INTEGER NOT NULL CHECK (send_count > 0)
);

CREATE INDEX IF NOT EXISTS mobile_customer_rate_last_sent_idx
  ON public.mobile_customer_verification_rate_limits (last_sent_at);

REVOKE ALL ON public.mobile_customer_verification_tokens FROM PUBLIC, anon, authenticated;
REVOKE ALL ON public.mobile_customer_verification_rate_limits FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.prepare_mobile_customer_verification()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth
AS $$
DECLARE
  auth_email TEXT;
BEGIN
  SELECT au.email
  INTO auth_email
  FROM auth.users AS au
  WHERE au.id = NEW."userID";

  IF NOT FOUND THEN
    NEW.email_verification_state := 'legacy';
    NEW.account_state := CASE WHEN NEW.status = 1 THEN 'active' ELSE 'inactive' END;
    RETURN NEW;
  END IF;

  IF auth_email IS NULL OR lower(auth_email) <> lower(NEW.email) THEN
    RAISE EXCEPTION 'Customer profile email must match its Supabase Auth account.';
  END IF;

  NEW.email_verification_state := 'pending';
  NEW.account_state := 'pending_verification';
  NEW.status := 0;

  UPDATE auth.users
  SET email_confirmed_at = NULL,
      updated_at = NOW()
  WHERE id = NEW."userID";

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_prepare_mobile_customer_verification ON public.users;
CREATE TRIGGER trg_prepare_mobile_customer_verification
  BEFORE INSERT ON public.users
  FOR EACH ROW
  EXECUTE FUNCTION public.prepare_mobile_customer_verification();

CREATE OR REPLACE FUNCTION public.track_mobile_customer_account_state()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = pg_catalog, public
AS $$
BEGIN
  IF NEW.status = 0 AND OLD.account_state IN ('active', 'pending_verification') THEN
    NEW.account_state := 'suspended';
  ELSIF OLD.status = 0 AND NEW.status = 1 AND OLD.account_state = 'suspended' THEN
    NEW.account_state := 'active';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_track_mobile_customer_account_state ON public.users;
CREATE TRIGGER trg_track_mobile_customer_account_state
  BEFORE UPDATE OF status ON public.users
  FOR EACH ROW
  EXECUTE FUNCTION public.track_mobile_customer_account_state();

CREATE OR REPLACE FUNCTION public.mobile_customer_issue_verification(
  p_email TEXT,
  p_email_key_hash TEXT,
  p_token_hash TEXT,
  p_expires_at TIMESTAMPTZ
)
RETURNS TABLE(result TEXT, recipient_email TEXT, display_name TEXT)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth
AS $$
DECLARE
  v_now TIMESTAMPTZ := NOW();
  v_limit public.mobile_customer_verification_rate_limits%ROWTYPE;
  v_user public.users%ROWTYPE;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended(p_email_key_hash, 0));

  DELETE FROM public.mobile_customer_verification_rate_limits
  WHERE last_sent_at < v_now - INTERVAL '1 day';

  SELECT *
  INTO v_limit
  FROM public.mobile_customer_verification_rate_limits
  WHERE email_key_hash = p_email_key_hash
  FOR UPDATE;

  IF NOT FOUND THEN
    INSERT INTO public.mobile_customer_verification_rate_limits (
      email_key_hash, window_started_at, last_sent_at, send_count
    ) VALUES (p_email_key_hash, v_now, v_now, 1);
  ELSIF v_limit.send_count >= 5
    AND v_limit.window_started_at > v_now - INTERVAL '1 hour' THEN
    RETURN QUERY SELECT 'rate_limited'::TEXT, NULL::TEXT, NULL::TEXT;
    RETURN;
  ELSIF v_limit.last_sent_at > v_now - INTERVAL '60 seconds' THEN
    RETURN QUERY SELECT 'rate_limited'::TEXT, NULL::TEXT, NULL::TEXT;
    RETURN;
  ELSIF v_limit.window_started_at <= v_now - INTERVAL '1 hour' THEN
    UPDATE public.mobile_customer_verification_rate_limits
    SET window_started_at = v_now, last_sent_at = v_now, send_count = 1
    WHERE email_key_hash = p_email_key_hash;
  ELSE
    UPDATE public.mobile_customer_verification_rate_limits
    SET last_sent_at = v_now, send_count = send_count + 1
    WHERE email_key_hash = p_email_key_hash;
  END IF;

  SELECT u.*
  INTO v_user
  FROM public.users AS u
  JOIN auth.users AS au ON au.id = u."userID"
  WHERE lower(u.email) = lower(trim(p_email))
    AND lower(au.email) = lower(trim(p_email))
    AND (
      (u.email_verification_state = 'pending'
        AND u.account_state = 'pending_verification'
        AND u.status = 0
        AND au.email_confirmed_at IS NULL)
      OR
      (u.email_verification_state = 'pending'
        AND u.account_state = 'active'
        AND u.status = 1
        AND au.email_confirmed_at IS NULL)
      OR
      (u.email_verification_state = 'legacy'
        AND u.account_state = 'active'
        AND u.status = 1)
    )
  FOR UPDATE OF u, au;

  IF NOT FOUND THEN
    RETURN QUERY SELECT 'not_eligible'::TEXT, NULL::TEXT, NULL::TEXT;
    RETURN;
  END IF;

  UPDATE public.mobile_customer_verification_tokens
  SET consumed_at = v_now
  WHERE user_id = v_user."userID"
    AND purpose = 'mobile_customer_activation'
    AND consumed_at IS NULL;

  DELETE FROM public.mobile_customer_verification_tokens
  WHERE user_id = v_user."userID"
    AND created_at < v_now - INTERVAL '30 days';

  INSERT INTO public.mobile_customer_verification_tokens (
    user_id, email, token_hash, expires_at
  ) VALUES (
    v_user."userID", v_user.email, p_token_hash, p_expires_at
  );

  RETURN QUERY SELECT 'issued'::TEXT, v_user.email, v_user.name;
END;
$$;

CREATE OR REPLACE FUNCTION public.mobile_customer_invalidate_verification(p_token_hash TEXT)
RETURNS VOID
LANGUAGE SQL
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
  UPDATE public.mobile_customer_verification_tokens
  SET consumed_at = NOW()
  WHERE token_hash = p_token_hash
    AND consumed_at IS NULL;
$$;

CREATE OR REPLACE FUNCTION public.mobile_customer_consume_verification(p_token_hash TEXT)
RETURNS TABLE(result TEXT)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth
AS $$
DECLARE
  v_token public.mobile_customer_verification_tokens%ROWTYPE;
  v_user public.users%ROWTYPE;
  v_auth_confirmed_at TIMESTAMPTZ;
  v_now TIMESTAMPTZ := NOW();
BEGIN
  SELECT *
  INTO v_token
  FROM public.mobile_customer_verification_tokens
  WHERE token_hash = p_token_hash
    AND purpose = 'mobile_customer_activation'
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN QUERY SELECT 'invalid'::TEXT;
    RETURN;
  END IF;

  IF v_token.consumed_at IS NOT NULL THEN
    RETURN QUERY SELECT 'already_used'::TEXT;
    RETURN;
  END IF;

  IF v_token.expires_at <= v_now THEN
    UPDATE public.mobile_customer_verification_tokens
    SET consumed_at = v_now
    WHERE id = v_token.id;
    RETURN QUERY SELECT 'expired'::TEXT;
    RETURN;
  END IF;

  SELECT u, au.email_confirmed_at
  INTO v_user, v_auth_confirmed_at
  FROM public.users AS u
  JOIN auth.users AS au ON au.id = u."userID"
  WHERE u."userID" = v_token.user_id
    AND lower(u.email) = lower(v_token.email)
    AND lower(au.email) = lower(v_token.email)
  FOR UPDATE OF u, au;

  IF NOT FOUND THEN
    UPDATE public.mobile_customer_verification_tokens
    SET consumed_at = v_now
    WHERE id = v_token.id;
    RETURN QUERY SELECT 'account_inactive'::TEXT;
    RETURN;
  END IF;

  UPDATE public.mobile_customer_verification_tokens
  SET consumed_at = v_now
  WHERE id = v_token.id;

  IF v_user.email_verification_state = 'pending'
    AND v_user.account_state IN ('pending_verification', 'active')
    AND v_user.status IN (0, 1)
    AND (
      (v_user.account_state = 'pending_verification' AND v_user.status = 0)
      OR (v_user.account_state = 'active' AND v_user.status = 1)
    )
    AND v_auth_confirmed_at IS NULL THEN
    UPDATE auth.users
    SET email_confirmed_at = v_now,
        updated_at = v_now
    WHERE id = v_user."userID"
      AND lower(email) = lower(v_token.email);

    IF NOT FOUND THEN
      RETURN QUERY SELECT 'account_inactive'::TEXT;
      RETURN;
    END IF;

    UPDATE public.users
    SET email_verification_state = 'verified',
        account_state = CASE
          WHEN account_state = 'pending_verification' THEN 'active'
          ELSE account_state
        END,
        status = CASE WHEN account_state = 'pending_verification' THEN 1 ELSE status END,
        updatedAt = v_now
    WHERE "userID" = v_user."userID"
      AND email_verification_state = 'pending'
      AND account_state = v_user.account_state
      AND status = v_user.status;

    IF NOT FOUND THEN
      RETURN QUERY SELECT 'account_inactive'::TEXT;
      RETURN;
    END IF;

    RETURN QUERY SELECT 'success'::TEXT;
    RETURN;
  END IF;

  IF v_user.email_verification_state = 'legacy'
    AND v_user.account_state = 'active'
    AND v_user.status = 1 THEN
    UPDATE auth.users
    SET email_confirmed_at = COALESCE(email_confirmed_at, v_now),
        updated_at = v_now
    WHERE id = v_user."userID"
      AND lower(email) = lower(v_token.email);

    IF NOT FOUND THEN
      RETURN QUERY SELECT 'account_inactive'::TEXT;
      RETURN;
    END IF;

    UPDATE public.users
    SET email_verification_state = 'verified',
        updatedAt = v_now
    WHERE "userID" = v_user."userID"
      AND email_verification_state = 'legacy'
      AND account_state = 'active'
      AND status = 1;

    IF FOUND THEN
      RETURN QUERY SELECT 'success'::TEXT;
      RETURN;
    END IF;
  END IF;

  RETURN QUERY SELECT 'account_inactive'::TEXT;
END;
$$;

REVOKE ALL ON FUNCTION public.mobile_customer_issue_verification(TEXT, TEXT, TEXT, TIMESTAMPTZ) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.mobile_customer_invalidate_verification(TEXT) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.mobile_customer_consume_verification(TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.mobile_customer_issue_verification(TEXT, TEXT, TEXT, TIMESTAMPTZ) TO service_role;
GRANT EXECUTE ON FUNCTION public.mobile_customer_invalidate_verification(TEXT) TO service_role;
GRANT EXECUTE ON FUNCTION public.mobile_customer_consume_verification(TEXT) TO service_role;

COMMENT ON COLUMN public.users.email_verification_state IS
  'pending: customer must verify; verified: confirmed by activation; legacy: pre-migration account requiring transition policy.';
COMMENT ON COLUMN public.users.account_state IS
  'Distinct from email verification: activation only transitions pending_verification accounts to active.';

NOTIFY pgrst, 'reload schema';
