-- 로컬 전용(운영 아님): 32번 리허설 파일을 가짜 바탕(base3)에서 돌려 보기 위한 운영 흉내.
-- 운영에 있는 것(auth.users·@test.com 시험 계정 5개·net 대기열·분류·파일 종류·필수 열)을 최소한으로 만든다.
\set ON_ERROR_STOP on
CREATE TABLE IF NOT EXISTS auth.users (id uuid PRIMARY KEY, email text, created_at timestamptz NOT NULL DEFAULT now());
CREATE SCHEMA IF NOT EXISTS net;
CREATE TABLE IF NOT EXISTS net.http_request_queue (id bigserial PRIMARY KEY);
CREATE TABLE IF NOT EXISTS public.market_subproduct_categories (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(), workspace_subject text NOT NULL, name text NOT NULL, slug text NOT NULL);
INSERT INTO public.market_subproduct_categories (workspace_subject, name, slug) VALUES ('korean', '국어 분류', 'ko'), ('english', '영어 분류', 'en');
ALTER TABLE public.market_items ADD COLUMN IF NOT EXISTS title text;
ALTER TABLE public.market_item_subproducts ADD COLUMN IF NOT EXISTS category_id uuid;
ALTER TABLE public.market_subproduct_files ADD COLUMN IF NOT EXISTS original_file_name text;
ALTER TABLE public.market_file_types ADD COLUMN IF NOT EXISTS extension text;
INSERT INTO public.market_file_types (workspace_subject, code, label, extension) VALUES ('korean', 'pdf', 'PDF', 'pdf'), ('english', 'pdf', 'PDF', 'pdf');
ALTER TABLE public.withdrawn_member_records
  ADD COLUMN IF NOT EXISTS operation_key text, ADD COLUMN IF NOT EXISTS withdrawn_at timestamptz, ADD COLUMN IF NOT EXISTS method text,
  ADD COLUMN IF NOT EXISTS actor_id uuid, ADD COLUMN IF NOT EXISTS had_payment boolean, ADD COLUMN IF NOT EXISTS result jsonb,
  ADD COLUMN IF NOT EXISTS policy_snapshot jsonb;
-- 시험 계정 5개(@test.com) + 실회원 흉내 1개 + 실제 자료 흉내 3개(이 행들은 리허설이 바꾸면 안 된다)
INSERT INTO auth.users (id, email, created_at)
SELECT gen_random_uuid(), 't' || i || '@test.com', now() - make_interval(days => 10 - i) FROM generate_series(1, 5) i;
INSERT INTO auth.users (id, email) VALUES (gen_random_uuid(), 'real-member@example.com');
INSERT INTO public.profiles (id, email) SELECT u.id, u.email FROM auth.users u;
INSERT INTO public.market_items (status, workspace_subject, subject_code, title)
SELECT 'published', 'korean', 'korean', '실제 자료 흉내 ' || i FROM generate_series(1, 3) i;
