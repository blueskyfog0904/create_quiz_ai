-- 되돌리기: 20261231100000_admin_owner_grant. 코드(대표로 지정 버튼)를 먼저 되돌린 뒤 적용한다.
-- 함수만 지운다. 이 함수로 이미 대표가 된 계정·작업 기록은 그대로 둔다(되돌릴 계정은 대표가 정해 따로 고친다).
SET LOCAL lock_timeout = '3s';
SET LOCAL statement_timeout = '60s';

DROP FUNCTION IF EXISTS public.grant_admin_owner(uuid, uuid);
