CREATE OR REPLACE FUNCTION public.member_notification_texts_problem(p_value jsonb)
 RETURNS text
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public', 'pg_temp'
AS $fn_member_notification_texts_problem$
DECLARE
  -- 종류 키(src/lib/member-notifications.ts MEMBER_NOTIFICATION_KIND_KEYS 와 같은 목록·순서). [28번] 끝의 두 종류를 더했다.
  v_kinds text[] := ARRAY['chargeCompleted', 'chargeRefundCompleted', 'chargeRefundBankTransfer', 'chargeRefundProviderFinalized',
    'supportAnswerCreated', 'supportAnswerEdited', 'creditGranted', 'creditRevoked', 'marketRefundApproved', 'marketRefundException',
    'marketRefundRejected', 'chargeRefundRejected', 'marketDownloadHoldExpiring', 'marketDownloadAfterExpiring',
    'marketPassExpiring', 'marketPassRefundCompleted', 'marketPassRefundRejected'];
  -- [28번] 값에 없어도 되는 종류(MEMBER_NOTIFICATION_OPTIONAL_KIND_KEYS 와 같은 목록). 없으면 보내지 않는다. 있으면 다른 종류와 같은 검사를 받는다.
  v_optional text[] := ARRAY['marketDownloadHoldExpiring', 'marketDownloadAfterExpiring',
    'marketPassExpiring', 'marketPassRefundCompleted', 'marketPassRefundRejected'];
  -- 끌 수 없고 내용에 {사유}가 꼭 있어야 하는 종류(Q2)
  v_locked text[] := ARRAY['creditRevoked', 'marketRefundRejected', 'chargeRefundRejected', 'marketPassRefundRejected'];
  -- 내용 없이 제목만 두는 종류(내용은 marketRefundMessage 문장 4개로 만든다)
  v_title_only text[] := ARRAY['marketRefundApproved', 'marketRefundException'];
  v_categories text[] := ARRAY['compensation', 'event', 'refund', 'other'];
  v_market text[] := ARRAY['base', 'reissued', 'missing', 'unknown'];
  v_broadcast text[] := ARRAY['memberLabel', 'allMembersDailyLimit', 'selfTestDailyLimit', 'notAdvertisingStatement',
    'notAdvertisingStatementVersion', 'redactedText'];
  v_kind text;
  v_item jsonb;
  v_text text;
  v_key text;
BEGIN
  IF p_value IS NULL OR jsonb_typeof(p_value) <> 'object' THEN
    RETURN 'value';
  END IF;
  IF ARRAY(SELECT k FROM jsonb_object_keys(p_value) k ORDER BY k) <> ARRAY['broadcast', 'kinds', 'marketRefundMessage', 'revision'] THEN
    RETURN 'keys';
  END IF;
  IF jsonb_typeof(p_value -> 'revision') <> 'number' OR (p_value ->> 'revision') !~ '^[1-9][0-9]{0,8}$' THEN
    RETURN 'revision';
  END IF;
  -- [28번] 모르는 키가 없고, 값에 없어도 되는 종류 말고는 모두 있어야 한다
  IF jsonb_typeof(p_value -> 'kinds') <> 'object'
     OR EXISTS (SELECT 1 FROM jsonb_object_keys(p_value -> 'kinds') k WHERE NOT k = ANY (v_kinds))
     OR EXISTS (SELECT 1 FROM unnest(v_kinds) k WHERE NOT k = ANY (v_optional) AND NOT (p_value -> 'kinds') ? k) THEN
    RETURN 'kinds';
  END IF;
  FOREACH v_kind IN ARRAY v_kinds LOOP
    CONTINUE WHEN v_kind = ANY (v_optional) AND NOT (p_value -> 'kinds') ? v_kind;
    v_item := p_value -> 'kinds' -> v_kind;
    IF jsonb_typeof(v_item) <> 'object'
       OR ARRAY(SELECT k FROM jsonb_object_keys(v_item) k ORDER BY k)
          <> (CASE WHEN v_kind = ANY (v_title_only) THEN ARRAY['enabled', 'title']
                   WHEN v_kind = 'creditGranted' THEN ARRAY['categoryLabels', 'enabled', 'message', 'title']
                   ELSE ARRAY['enabled', 'message', 'title'] END) THEN
      RETURN 'kinds.' || v_kind;
    END IF;
    IF jsonb_typeof(v_item -> 'enabled') <> 'boolean' OR (v_kind = ANY (v_locked) AND (v_item -> 'enabled') <> 'true'::jsonb) THEN
      RETURN 'kinds.' || v_kind || '.enabled';
    END IF;
    v_text := CASE WHEN jsonb_typeof(v_item -> 'title') = 'string' THEN v_item ->> 'title' END;
    IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 100 OR v_text ~ '[\r\n]' THEN
      RETURN 'kinds.' || v_kind || '.title';
    END IF;
    IF NOT v_kind = ANY (v_title_only) THEN
      v_text := CASE WHEN jsonb_typeof(v_item -> 'message') = 'string' THEN v_item ->> 'message' END;
      IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 500 OR (v_kind = ANY (v_locked) AND strpos(v_text, '{사유}') = 0) THEN
        RETURN 'kinds.' || v_kind || '.message';
      END IF;
    END IF;
  END LOOP;
  v_item := p_value #> '{kinds,creditGranted,categoryLabels}';
  IF jsonb_typeof(v_item) <> 'object' OR ARRAY(SELECT k FROM jsonb_object_keys(v_item) k ORDER BY k) <> ARRAY(SELECT k FROM unnest(v_categories) k ORDER BY k) THEN
    RETURN 'kinds.creditGranted.categoryLabels';
  END IF;
  FOREACH v_key IN ARRAY v_categories LOOP
    v_text := CASE WHEN jsonb_typeof(v_item -> v_key) = 'string' THEN v_item ->> v_key END;
    IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 20 OR v_text ~ '[\r\n]' THEN
      RETURN 'kinds.creditGranted.categoryLabels.' || v_key;
    END IF;
  END LOOP;
  v_item := p_value -> 'marketRefundMessage';
  IF jsonb_typeof(v_item) <> 'object' OR ARRAY(SELECT k FROM jsonb_object_keys(v_item) k ORDER BY k) <> ARRAY(SELECT k FROM unnest(v_market) k ORDER BY k) THEN
    RETURN 'marketRefundMessage';
  END IF;
  FOREACH v_key IN ARRAY v_market LOOP
    v_text := CASE WHEN jsonb_typeof(v_item -> v_key) = 'string' THEN v_item ->> v_key END;
    IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 300 OR v_text ~ '[\r\n]' THEN
      RETURN 'marketRefundMessage.' || v_key;
    END IF;
  END LOOP;
  v_item := p_value -> 'broadcast';
  IF jsonb_typeof(v_item) <> 'object' OR ARRAY(SELECT k FROM jsonb_object_keys(v_item) k ORDER BY k) <> ARRAY(SELECT k FROM unnest(v_broadcast) k ORDER BY k) THEN
    RETURN 'broadcast';
  END IF;
  v_text := CASE WHEN jsonb_typeof(v_item -> 'memberLabel') = 'string' THEN v_item ->> 'memberLabel' END;
  IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 10 OR v_text ~ '[\r\n]' THEN
    RETURN 'broadcast.memberLabel';
  END IF;
  IF jsonb_typeof(v_item -> 'allMembersDailyLimit') <> 'number' OR (v_item ->> 'allMembersDailyLimit') !~ '^[1-5]$' THEN
    RETURN 'broadcast.allMembersDailyLimit';
  END IF;
  IF jsonb_typeof(v_item -> 'selfTestDailyLimit') <> 'number' OR (v_item ->> 'selfTestDailyLimit') !~ '^([1-9]|[1-4][0-9]|50)$' THEN
    RETURN 'broadcast.selfTestDailyLimit';
  END IF;
  v_text := CASE WHEN jsonb_typeof(v_item -> 'notAdvertisingStatement') = 'string' THEN v_item ->> 'notAdvertisingStatement' END;
  IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 500 THEN
    RETURN 'broadcast.notAdvertisingStatement';
  END IF;
  IF jsonb_typeof(v_item -> 'notAdvertisingStatementVersion') <> 'number' OR (v_item ->> 'notAdvertisingStatementVersion') !~ '^[1-9][0-9]{0,8}$' THEN
    RETURN 'broadcast.notAdvertisingStatementVersion';
  END IF;
  -- 가림 문구는 기록 표 제목 칸(60자·한 줄)에 들어간다
  v_text := CASE WHEN jsonb_typeof(v_item -> 'redactedText') = 'string' THEN v_item ->> 'redactedText' END;
  IF v_text IS NULL OR btrim(v_text) = '' OR char_length(v_text) > 60 OR v_text ~ '[\r\n]' THEN
    RETURN 'broadcast.redactedText';
  END IF;
  RETURN NULL;
END;
$fn_member_notification_texts_problem$;
