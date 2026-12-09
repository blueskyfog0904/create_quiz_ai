-- 로컬 M3 검증용: 운영 열 모양(제약 없음). 운영에는 쓰지 않는다.
CREATE TABLE public.checkout_attempts (
  id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
  user_id uuid,
  checkout_attempt_id uuid,
  claimed_provider text,
  plan_id uuid,
  request_fingerprint text,
  payment_order_id uuid,
  status text DEFAULT 'claimed'::text,
  expires_at timestamptz,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now()
);
CREATE TABLE public.credit_sources (
  id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
  user_id uuid,
  plan_id uuid,
  initial_credits integer,
  remaining_credits integer,
  status text DEFAULT 'active'::text,
  purchased_at timestamptz DEFAULT now(),
  expires_at timestamptz,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),
  source_category text DEFAULT 'plan_purchase'::text,
  payment_order_id uuid
);
CREATE TABLE public.credit_transactions (
  id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
  user_id uuid,
  type text,
  amount integer,
  balance_after integer,
  description text,
  source_id uuid,
  resource_type text,
  resource_id uuid,
  created_at timestamptz DEFAULT now(),
  operation_key text,
  original_operation_key text
);
CREATE TABLE public.generate_listboard_generation_jobs (
  id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
  post_id uuid,
  user_id uuid,
  status text DEFAULT 'queued'::text,
  selected_problem_type_ids uuid[] DEFAULT '{}'::uuid[],
  requested_item_count integer DEFAULT 0,
  requested_type_count integer DEFAULT 0,
  requested_generation_count integer DEFAULT 0,
  completed_count integer DEFAULT 0,
  failed_count integer DEFAULT 0,
  cancelled_count integer DEFAULT 0,
  credit_reserved integer DEFAULT 0,
  credit_charged integer DEFAULT 0,
  started_at timestamptz,
  finished_at timestamptz,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),
  grade_level text,
  difficulty text,
  workspace_subject text DEFAULT 'english'::text,
  last_run_at timestamptz,
  last_recovered_at timestamptz,
  last_error_code text,
  last_error_message text,
  selection_hash text
);
ALTER TABLE public.market_purchase_orders ADD COLUMN IF NOT EXISTS id uuid DEFAULT gen_random_uuid();
ALTER TABLE public.market_purchase_orders ADD COLUMN IF NOT EXISTS workspace_subject text;
ALTER TABLE public.market_purchase_orders ADD COLUMN IF NOT EXISTS user_id uuid;
ALTER TABLE public.market_purchase_orders ADD COLUMN IF NOT EXISTS item_id uuid;
ALTER TABLE public.market_purchase_orders ADD COLUMN IF NOT EXISTS purchase_type text;
ALTER TABLE public.market_purchase_orders ADD COLUMN IF NOT EXISTS idempotency_key text;
ALTER TABLE public.market_purchase_orders ADD COLUMN IF NOT EXISTS original_price_credits integer DEFAULT 0;
ALTER TABLE public.market_purchase_orders ADD COLUMN IF NOT EXISTS charged_credits integer DEFAULT 0;
ALTER TABLE public.market_purchase_orders ADD COLUMN IF NOT EXISTS status text DEFAULT 'completed'::text;
ALTER TABLE public.market_purchase_orders ADD COLUMN IF NOT EXISTS legacy_purchase_id uuid;
ALTER TABLE public.market_purchase_orders ADD COLUMN IF NOT EXISTS created_at timestamptz DEFAULT now();
ALTER TABLE public.market_purchase_orders ADD COLUMN IF NOT EXISTS updated_at timestamptz DEFAULT now();
ALTER TABLE public.market_purchase_orders ADD COLUMN IF NOT EXISTS credit_consumptions jsonb;
ALTER TABLE public.market_purchase_orders ADD COLUMN IF NOT EXISTS checkout_batch_id uuid;
ALTER TABLE public.market_purchase_orders ADD COLUMN IF NOT EXISTS refund_committed_credits integer DEFAULT 0;
ALTER TABLE public.market_purchase_orders ADD COLUMN IF NOT EXISTS refunded_credits integer DEFAULT 0;
ALTER TABLE public.market_purchase_orders ADD COLUMN IF NOT EXISTS refund_period_days integer;
ALTER TABLE public.market_purchase_orders ADD COLUMN IF NOT EXISTS download_hold_days integer;
ALTER TABLE public.market_purchase_orders ADD COLUMN IF NOT EXISTS download_after_days integer;
ALTER TABLE public.market_purchase_orders ADD COLUMN IF NOT EXISTS download_first_at timestamptz;
ALTER TABLE public.market_purchase_orders ADD COLUMN IF NOT EXISTS download_expires_at timestamptz;
ALTER TABLE public.market_purchase_orders ADD COLUMN IF NOT EXISTS download_reminded_expires_at timestamptz;
CREATE TABLE public.market_refund_reissued_sources (
  source_id uuid,
  request_id uuid,
  original_source_id uuid,
  created_at timestamptz DEFAULT clock_timestamp()
);
CREATE TABLE public.market_refund_requests (
  id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
  workspace_subject text,
  user_id uuid,
  item_id uuid,
  target_kind text,
  legacy_purchase_id uuid,
  order_id uuid,
  requested_refund_credits integer,
  approved_refund_credits integer,
  status text DEFAULT 'pending'::text,
  reason text,
  admin_note text,
  eligibility_snapshot jsonb DEFAULT '{}'::jsonb,
  processed_by uuid,
  processed_at timestamptz,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),
  refund_kind text DEFAULT 'full'::text,
  refund_subproduct_ids uuid[],
  allocated_items jsonb,
  requested_by uuid,
  support_ticket_id uuid,
  claim_received_at timestamptz,
  claim_type text,
  claim_channel text,
  prior_request_id uuid,
  reject_code text,
  redaction_reviewed_at timestamptz
);
CREATE TABLE public.payment_admin_actions (
  id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
  actor_id uuid,
  action text,
  payment_order_id uuid,
  refund_request_id uuid,
  before_state jsonb DEFAULT '{}'::jsonb,
  after_state jsonb DEFAULT '{}'::jsonb,
  note text,
  recovered_credits integer,
  unrecovered_credits integer,
  external_method text,
  details jsonb DEFAULT '{}'::jsonb,
  created_at timestamptz DEFAULT now()
);
CREATE TABLE public.payment_history (
  id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
  user_id uuid,
  source_id uuid,
  plan_id uuid,
  amount integer,
  payment_method text DEFAULT 'test'::text,
  payment_key text,
  status text DEFAULT 'completed'::text,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),
  payment_order_id uuid,
  order_id text,
  provider text,
  provider_status text,
  approved_at timestamptz
);
CREATE TABLE public.payment_orders (
  id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
  user_id uuid,
  order_id text,
  plan_id uuid,
  plan_name_snapshot text,
  expected_amount integer,
  expected_credits integer,
  provider text,
  environment text,
  mid text,
  payment_key text,
  provider_method text,
  provider_status text,
  status text DEFAULT 'ready'::text,
  confirm_idempotency_key text,
  cancel_idempotency_key text,
  failure_code text,
  failure_message text,
  source_id uuid,
  payment_history_id uuid,
  expires_at timestamptz,
  approved_at timestamptz,
  fulfilled_at timestamptz,
  canceled_at timestamptz,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),
  checkout_attempt_id uuid,
  request_fingerprint text,
  provider_environment text,
  provider_merchant_id text,
  partner_order_id text,
  partner_user_id text,
  tax_free_amount integer DEFAULT 0,
  vat_amount integer,
  checkout_expires_at timestamptz,
  confirm_expires_at timestamptz,
  ready_requested_at timestamptz,
  ready_expires_at timestamptz,
  reconcile_attempt_count integer DEFAULT 0,
  next_reconcile_at timestamptz,
  last_reconciled_at timestamptz,
  last_reconcile_error_code text,
  last_reconcile_error_message text,
  payment_method_code text
);
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS id uuid DEFAULT gen_random_uuid();
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS payment_order_id uuid;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS provider text;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS provider_merchant_id text;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS provider_transaction_id text;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS provider_approval_id text;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS provider_status text;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS payment_method_type text;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS callback_state_hash text;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS callback_state_expires_at timestamptz;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS callback_state_consumed_at timestamptz;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS result_token_hash text;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS result_token_expires_at timestamptz;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS next_redirect_pc_url text;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS next_redirect_mobile_url text;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS next_redirect_app_url text;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS ready_stored_at timestamptz;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS reconcile_attempt_count integer DEFAULT 0;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS next_reconcile_at timestamptz;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS last_reconciled_at timestamptz;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS last_error_code text;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS last_error_message text;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS created_at timestamptz DEFAULT now();
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS updated_at timestamptz DEFAULT now();
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS paid_feedback_recorded_at timestamptz;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS paid_amount integer;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS cancel_feedback_recorded_at timestamptz;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS partial_cancel_feedback_recorded_at timestamptz;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS admin_paid_confirmed_at timestamptz;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS fulfillment_attempt_count integer DEFAULT 0;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS cancel_processed_at timestamptz;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS partial_cancel_processed_at timestamptz;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS provider_paid_at timestamptz;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS provider_cancelled_at timestamptz;
ALTER TABLE public.payment_provider_transactions ADD COLUMN IF NOT EXISTS partial_cancel_amount integer;
CREATE TABLE public.payment_reconciliation_runs (
  id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
  status text,
  batch_limit integer,
  backlog_at_start integer DEFAULT 0,
  processed_count integer DEFAULT 0,
  succeeded_count integer DEFAULT 0,
  retry_count integer DEFAULT 0,
  manual_review_count integer DEFAULT 0,
  started_at timestamptz DEFAULT now(),
  heartbeat_at timestamptz DEFAULT now(),
  lease_expires_at timestamptz,
  completed_at timestamptz,
  last_error_code text,
  last_error_message text,
  created_at timestamptz DEFAULT now()
);
CREATE TABLE public.payment_reconciliation_scheduler (
  id smallint DEFAULT 1 PRIMARY KEY,
  lease_owner uuid,
  lease_expires_at timestamptz,
  last_started_at timestamptz,
  last_succeeded_at timestamptz,
  last_completed_at timestamptz,
  consecutive_failures integer DEFAULT 0,
  last_error_code text,
  last_error_message text,
  updated_at timestamptz DEFAULT now()
);
ALTER TABLE public.payment_runtime_config ADD COLUMN IF NOT EXISTS id boolean DEFAULT true;
ALTER TABLE public.payment_runtime_config ADD COLUMN IF NOT EXISTS accepted_provider_environment text DEFAULT 'disabled'::text;
ALTER TABLE public.payment_runtime_config ADD COLUMN IF NOT EXISTS master_accepts_new_orders boolean DEFAULT false;
ALTER TABLE public.payment_runtime_config ADD COLUMN IF NOT EXISTS kakaopay_accepts_new_orders boolean DEFAULT false;
ALTER TABLE public.payment_runtime_config ADD COLUMN IF NOT EXISTS kakaopay_merchant_id text;
ALTER TABLE public.payment_runtime_config ADD COLUMN IF NOT EXISTS changed_at timestamptz DEFAULT now();
ALTER TABLE public.payment_runtime_config ADD COLUMN IF NOT EXISTS changed_by text;
ALTER TABLE public.payment_runtime_config ADD COLUMN IF NOT EXISTS change_ticket text;
ALTER TABLE public.payment_runtime_config ADD COLUMN IF NOT EXISTS payapp_accepts_new_orders boolean DEFAULT false;
ALTER TABLE public.payment_runtime_config ADD COLUMN IF NOT EXISTS payapp_merchant_id text;
CREATE TABLE public.point_charge_checkout_acks (
  id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
  user_id uuid,
  checkout_attempt_id uuid,
  plan_id uuid,
  plan_name text,
  amount integer,
  credits integer,
  refund_days integer,
  notice_text text,
  notice_sha256 text,
  refund_policy_sha256 text,
  created_at timestamptz DEFAULT clock_timestamp(),
  terms_policy_sha256 text,
  consent_format smallint DEFAULT 1,
  consent_details jsonb
);
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS id uuid;
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS email text;
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS phone text;
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS birthdate date;
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS organization text;
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS gender text;
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS address text;
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS provider text DEFAULT 'email'::text;
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS kakao_id text;
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS kakao_email text;
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS avatar_url text;
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS is_admin boolean DEFAULT false;
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS created_at timestamptz DEFAULT timezone('utc'::text, now());
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS updated_at timestamptz DEFAULT timezone('utc'::text, now());
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS role text;
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS credits integer DEFAULT 0;
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS signup_completed boolean DEFAULT true;
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS display_tag text;
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS admin_role text;
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS withdrawn_at timestamptz;
CREATE TABLE public.refund_requests (
  id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
  user_id uuid,
  source_id uuid,
  reason text,
  status text DEFAULT 'pending'::text,
  admin_note text,
  processed_by uuid,
  processed_at timestamptz,
  created_at timestamptz DEFAULT now(),
  updated_at timestamptz DEFAULT now(),
  payment_order_id uuid,
  refund_amount integer,
  cancel_idempotency_key text,
  provider_cancel_transaction_key text,
  provider_cancelled_at timestamptz,
  attempt_count integer DEFAULT 0,
  next_attempt_at timestamptz,
  last_error_code text,
  last_error_message text,
  provider text,
  origin text DEFAULT 'user'::text,
  held_reissued_source_ids uuid[] DEFAULT '{}'::uuid[],
  redaction_reviewed_at timestamptz,
  member_reject_reason text
);
CREATE TABLE public.signup_consent_items (
  id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
  key text,
  label text,
  content text DEFAULT ''::text,
  required boolean,
  policy_slug text,
  required_lock boolean,
  sort_order integer DEFAULT 0,
  is_active boolean DEFAULT true,
  version integer DEFAULT 1,
  created_at timestamptz DEFAULT clock_timestamp(),
  updated_at timestamptz DEFAULT clock_timestamp()
);
CREATE TABLE public.support_ticket_answer_revisions (
  id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
  ticket_id uuid,
  previous_response text,
  previous_shown_at timestamptz,
  edited_by uuid,
  reason text,
  created_at timestamptz DEFAULT clock_timestamp(),
  redaction_reviewed_at timestamptz
);
CREATE TABLE public.support_ticket_categories (
  id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
  slug text,
  name text,
  description text,
  help_text text,
  guide_items jsonb DEFAULT '[]'::jsonb,
  subject_placeholder text,
  message_placeholder text,
  sort_order integer DEFAULT 0,
  is_active boolean DEFAULT true,
  deleted_at timestamptz,
  created_by uuid,
  updated_by uuid,
  created_at timestamptz DEFAULT timezone('utc'::text, now()),
  updated_at timestamptz DEFAULT timezone('utc'::text, now())
);
CREATE TABLE public.support_ticket_revisions (
  id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
  ticket_id uuid,
  subject text,
  message text,
  category_id uuid,
  written_at timestamptz,
  created_at timestamptz DEFAULT clock_timestamp(),
  redaction_reviewed_at timestamptz
);
CREATE TABLE public.support_tickets (
  id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
  created_at timestamptz DEFAULT timezone('utc'::text, now()),
  updated_at timestamptz DEFAULT timezone('utc'::text, now()),
  user_id uuid,
  subject text,
  message text,
  status text DEFAULT 'pending'::text,
  admin_response text,
  responded_at timestamptz,
  is_deleted_by_user boolean DEFAULT false,
  category_id uuid,
  category_snapshot jsonb,
  member_updated_at timestamptz,
  redaction_reviewed_at timestamptz,
  response_edited_at timestamptz
);
CREATE TABLE public.user_consents (
  id uuid DEFAULT gen_random_uuid() PRIMARY KEY,
  seq bigint,
  user_id uuid,
  item_id uuid,
  item_version integer,
  agreed boolean,
  source text,
  created_at timestamptz DEFAULT clock_timestamp(),
  policy_sha256 text
);
INSERT INTO public.payment_reconciliation_scheduler (id, last_started_at, last_succeeded_at, consecutive_failures) VALUES (1, now(), now(), 0);
ALTER TABLE public.payment_webhook_events ADD COLUMN IF NOT EXISTS received_at timestamptz DEFAULT now(),
  ADD COLUMN IF NOT EXISTS processed_at timestamptz, ADD COLUMN IF NOT EXISTS provider_retry_count integer DEFAULT 0;
-- 32번 M2 사전 확인 8판 항목(계획 13-2, 2026-12-09 추가) — 운영 흉내: 통보 표 CHECK 2개·충전 환불 알림 트리거(정의 문자열만 같게)·authenticator 설정.
--   인기 자료·상품 순위 함수 두 개는 load_base3.sh 가 defs/ 의 운영 원문으로 만든다(지문 fd886cd9…·0329e9c0…).
ALTER TABLE public.payment_webhook_events
  ADD CONSTRAINT payment_webhook_events_processing_status_check CHECK (processing_status = ANY (ARRAY['pending', 'completed', 'ignored', 'failed'])),
  ADD CONSTRAINT payment_webhook_events_provider_retry_count_check CHECK (provider_retry_count >= 0);
CREATE FUNCTION public.admin_event_on_payment_refund_needs_action() RETURNS trigger LANGUAGE plpgsql AS $f$ BEGIN RETURN NULL; END $f$;
CREATE TRIGGER trg_admin_event_payment_refund_needs_action AFTER UPDATE ON public.refund_requests FOR EACH ROW
  WHEN ((OLD.status IS DISTINCT FROM NEW.status OR OLD.origin IS DISTINCT FROM NEW.origin) AND NEW.status = ANY (ARRAY['retryable_failed', 'manual_review']))
  EXECUTE FUNCTION public.admin_event_on_payment_refund_needs_action();
ALTER ROLE authenticator SET session_preload_libraries = supautils, safeupdate;
ALTER ROLE authenticator SET statement_timeout = '8s';
ALTER ROLE authenticator SET lock_timeout = '8s';
