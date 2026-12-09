-- 로컬 검증용 최소 운영 모양(운영 열·제약 조회 결과로 만듦). 운영에는 쓰지 않는다.
\set ON_ERROR_STOP on
DO $r$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; CREATE ROLE authenticated NOLOGIN; CREATE ROLE service_role NOLOGIN; CREATE ROLE authenticator LOGIN; END IF; END $r$;
CREATE SCHEMA extensions; CREATE SCHEMA supabase_migrations; CREATE SCHEMA auth;
CREATE TABLE supabase_migrations.schema_migrations (version text PRIMARY KEY, name text, statements text[]);
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$ SELECT NULLIF(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
CREATE FUNCTION auth.role() RETURNS text LANGUAGE sql STABLE AS $$ SELECT current_setting('request.jwt.claim.role', true) $$;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON TABLES TO anon, authenticated, service_role;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON FUNCTIONS TO anon, authenticated, service_role;
ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA public GRANT ALL ON SEQUENCES TO anon, authenticated, service_role;

CREATE TABLE public.profiles (id uuid PRIMARY KEY, email text, is_admin boolean DEFAULT false, admin_role text, withdrawn_at timestamptz,
  credits integer NOT NULL DEFAULT 0, created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now());
CREATE TABLE public.admin_permission_grants (user_id uuid NOT NULL, permission text NOT NULL, limits jsonb NOT NULL DEFAULT '{}', granted_by uuid NOT NULL, granted_at timestamptz NOT NULL DEFAULT now());
CREATE TABLE public.admin_audit_log (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), actor_id uuid, actor_email text, action text, target_type text, target_id text,
  target_user_id uuid, amount integer, reason text, details jsonb, request_id text, created_at timestamptz DEFAULT now());
CREATE TABLE public.admin_events (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), kind text NOT NULL, severity text NOT NULL, title text NOT NULL, body text,
  link text NOT NULL, ref_table text, ref_id uuid, required_permission text NOT NULL, delivery text NOT NULL DEFAULT 'full'::text, dedupe_key text,
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT admin_events_severity_check CHECK (severity = ANY (ARRAY['info','warning','critical'])),
  CONSTRAINT admin_events_delivery_check CHECK (delivery = ANY (ARRAY['full','screen'])),
  CONSTRAINT admin_events_dedupe_key_key UNIQUE (dedupe_key));
CREATE TABLE public.system_settings (key text PRIMARY KEY, value jsonb NOT NULL, description text, updated_at timestamptz NOT NULL DEFAULT now());
ALTER TABLE public.system_settings ENABLE ROW LEVEL SECURITY;
DO $$ DECLARE k text; BEGIN
  FOREACH k IN ARRAY ARRAY['admin_alert_settings','admin_credit_grant_limits','coupon_content','coupon_policy','market_purchase_policy','member_notification_texts',
    'member_suspension_policy','member_withdrawal_policy','point_charge_policy','policy_upcoming_documents','sales_report_content','signup_consent_texts',
    'site_footer_content','site_notice_popup'] LOOP
    EXECUTE format('CREATE POLICY %I ON public.system_settings AS RESTRICTIVE FOR UPDATE USING (key <> %L) WITH CHECK (key <> %L)', 'system_settings_' || k || '_no_client_write', k, k);
  END LOOP; END $$;
CREATE TABLE public.market_items (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), title text NOT NULL DEFAULT 'x', status text NOT NULL DEFAULT 'draft',
  is_active boolean NOT NULL DEFAULT true, deleted_at timestamptz, subject_code text NOT NULL DEFAULT 'english', workspace_subject text NOT NULL DEFAULT 'english',
  created_at timestamptz NOT NULL DEFAULT now(), updated_at timestamptz NOT NULL DEFAULT now(), UNIQUE (id, workspace_subject));
CREATE TABLE public.market_item_subproducts (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), item_id uuid NOT NULL, workspace_subject text NOT NULL, title text NOT NULL DEFAULT 's',
  is_active boolean DEFAULT true, deleted_at timestamptz, UNIQUE (id, workspace_subject));
CREATE TABLE public.market_file_types (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), workspace_subject text NOT NULL, code text NOT NULL DEFAULT 'pdf', label text NOT NULL DEFAULT 'PDF',
  is_active boolean NOT NULL DEFAULT true, deleted_at timestamptz, UNIQUE (id, workspace_subject));
CREATE TABLE public.market_subproduct_files (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), item_id uuid NOT NULL, subproduct_id uuid NOT NULL, workspace_subject text NOT NULL,
  file_type_id uuid NOT NULL, storage_bucket text NOT NULL DEFAULT 'b', storage_path text NOT NULL DEFAULT 'p', is_active boolean NOT NULL DEFAULT true, deleted_at timestamptz);
CREATE TABLE public.market_item_files (id uuid PRIMARY KEY DEFAULT gen_random_uuid());
CREATE TABLE public.market_entitlements (id uuid PRIMARY KEY DEFAULT gen_random_uuid());
CREATE TABLE public.market_purchase_orders (id uuid PRIMARY KEY DEFAULT gen_random_uuid());
CREATE TABLE public.market_purchases (id uuid PRIMARY KEY DEFAULT gen_random_uuid());
CREATE TABLE public.market_download_events (
  id uuid NOT NULL DEFAULT gen_random_uuid(), user_id uuid NOT NULL, item_id uuid NOT NULL, file_id uuid, purchase_id uuid, asset_kind text NOT NULL, ip_address text,
  created_at timestamptz NOT NULL DEFAULT now(), workspace_subject text NOT NULL DEFAULT 'english'::text, event_target_type text DEFAULT 'legacy_asset'::text,
  order_id uuid, entitlement_id uuid, subproduct_file_id uuid, signed_url_expires_at timestamptz, user_agent text,
  CONSTRAINT market_download_events_pkey PRIMARY KEY (id),
  CONSTRAINT market_download_events_asset_kind_check CHECK ((asset_kind = ANY (ARRAY['sample'::text, 'pdf'::text, 'hwp'::text, 'zip'::text, 'subproduct_file'::text]))),
  CONSTRAINT market_download_events_entitlement_id_fkey FOREIGN KEY (entitlement_id) REFERENCES market_entitlements(id) ON DELETE SET NULL,
  CONSTRAINT market_download_events_event_target_type_check CHECK ((event_target_type = ANY (ARRAY['legacy_asset'::text, 'subproduct_file'::text]))),
  CONSTRAINT market_download_events_file_id_fkey FOREIGN KEY (file_id) REFERENCES market_item_files(id) ON DELETE CASCADE,
  CONSTRAINT market_download_events_item_id_fkey FOREIGN KEY (item_id) REFERENCES market_items(id) ON DELETE RESTRICT,
  CONSTRAINT market_download_events_order_id_fkey FOREIGN KEY (order_id) REFERENCES market_purchase_orders(id) ON DELETE SET NULL,
  CONSTRAINT market_download_events_purchase_id_fkey FOREIGN KEY (purchase_id) REFERENCES market_purchases(id) ON DELETE SET NULL,
  CONSTRAINT market_download_events_subproduct_file_id_fkey FOREIGN KEY (subproduct_file_id) REFERENCES market_subproduct_files(id) ON DELETE SET NULL,
  CONSTRAINT market_download_events_target_check CHECK ((((event_target_type = 'legacy_asset'::text) AND (file_id IS NOT NULL) AND (subproduct_file_id IS NULL)) OR ((event_target_type = 'subproduct_file'::text) AND (subproduct_file_id IS NOT NULL) AND (order_id IS NOT NULL) AND (entitlement_id IS NOT NULL)))),
  CONSTRAINT market_download_events_user_id_fkey FOREIGN KEY (user_id) REFERENCES profiles(id) ON DELETE CASCADE,
  CONSTRAINT market_download_events_workspace_subject_check CHECK ((workspace_subject = ANY (ARRAY['english'::text, 'korean'::text]))));
CREATE FUNCTION public.market_download_events_mark_first_download() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RETURN NULL; END $$;
CREATE TRIGGER trg_market_download_events_first_download AFTER INSERT ON public.market_download_events FOR EACH ROW
  WHEN (((new.event_target_type = 'subproduct_file'::text) AND (new.order_id IS NOT NULL))) EXECUTE FUNCTION market_download_events_mark_first_download();
CREATE TABLE public.payment_methods (code text PRIMARY KEY, label text NOT NULL, provider text NOT NULL, provider_pay_types integer[], is_enabled boolean NOT NULL DEFAULT true);
CREATE TABLE public.payment_runtime_config (id boolean PRIMARY KEY DEFAULT true, master_accepts_new_orders boolean NOT NULL DEFAULT false,
  payapp_accepts_new_orders boolean NOT NULL DEFAULT false, payapp_merchant_id text);
CREATE TABLE public.payment_provider_transactions (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), provider text NOT NULL, provider_transaction_id text UNIQUE);
CREATE TABLE public.payment_webhook_events (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), transmission_id text NOT NULL UNIQUE, event_type text NOT NULL DEFAULT 'x',
  order_id text, payload_hash text NOT NULL DEFAULT 'x', processing_status text NOT NULL DEFAULT 'pending', last_error_code text);
CREATE TABLE public.payment_reconciliation_alerts (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), code text NOT NULL, severity text NOT NULL, message text NOT NULL,
  details jsonb NOT NULL DEFAULT '{}'::jsonb, created_at timestamptz NOT NULL DEFAULT now(), resolved_at timestamptz,
  CONSTRAINT payment_reconciliation_alerts_severity_check CHECK ((severity = ANY (ARRAY['warning'::text, 'critical'::text]))));
CREATE UNIQUE INDEX payment_reconciliation_alerts_active_key ON public.payment_reconciliation_alerts USING btree (code, COALESCE((details ->> 'payment_order_id'::text), (details ->> 'mul_no'::text), (details ->> 'dedupe_key'::text), ''::text)) WHERE (resolved_at IS NULL);
CREATE TABLE public.member_suspensions (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid NOT NULL, scope text NOT NULL, blocks_download boolean NOT NULL,
  reason_code text NOT NULL DEFAULT 'x', reason_label text NOT NULL DEFAULT 'x', member_reason text NOT NULL DEFAULT 'x', starts_at timestamptz NOT NULL DEFAULT now(),
  ends_at timestamptz, lifted_at timestamptz, first_seen_at timestamptz);
CREATE TABLE public.member_withdrawal_requests (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid NOT NULL, status text NOT NULL DEFAULT 'pending');
CREATE TABLE public.withdrawn_member_records (user_id uuid PRIMARY KEY);
CREATE TABLE public.withdrawn_member_record_events (id uuid PRIMARY KEY DEFAULT gen_random_uuid(), user_id uuid NOT NULL REFERENCES withdrawn_member_records(user_id) ON DELETE RESTRICT,
  kind text NOT NULL, ref_id uuid, details jsonb NOT NULL DEFAULT '{}'::jsonb, actor_id uuid, created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  CONSTRAINT withdrawn_member_record_events_kind_check CHECK ((kind = ANY (ARRAY['late_payment'::text, 'held_order_closed'::text, 'manual_refund'::text, 'market_cash_refund'::text, 'note'::text]))));
CREATE UNIQUE INDEX withdrawn_member_record_events_ref_key ON public.withdrawn_member_record_events USING btree (user_id, kind, ref_id) WHERE ((ref_id IS NOT NULL) AND (kind <> 'market_cash_refund'::text));
INSERT INTO public.system_settings (key, value) VALUES ('member_notification_texts', '{"kinds": {"chargeCompleted": {}}}'), ('site_footer_content', '{}');
INSERT INTO public.payment_methods VALUES ('card', '카드', 'payapp', ARRAY[1], true);
INSERT INTO public.payment_runtime_config VALUES (true, true, true, 'merchant1');
