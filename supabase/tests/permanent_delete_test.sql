-- Disposable PostgreSQL only. Run after auth stub, foundation migration, and permanent-delete migration.
\set ON_ERROR_STOP on
-- seed as superuser
INSERT INTO private.weekly_planner_v2_work_logs
(id,user_id,work_date,project_name,work_description,started_at,ended_at,actual_seconds,timer_status,input_method,version,deleted_at) VALUES
('a1111111-1111-4111-8111-111111111111','11111111-1111-4111-8111-111111111111','2099-01-01','P','owner deleted','2099-01-01T00:00:00Z','2099-01-01T01:00:00Z',3600,'completed','manual',4,now()),
('a2222222-2222-4222-8222-222222222222','22222222-2222-4222-8222-222222222222','2099-01-01','P','other deleted','2099-01-01T00:00:00Z','2099-01-01T01:00:00Z',3600,'completed','manual',2,now()),
('a3333333-3333-4333-8333-333333333333','11111111-1111-4111-8111-111111111111','2099-01-01','P','owner undeleted','2099-01-01T00:00:00Z','2099-01-01T01:00:00Z',3600,'completed','manual',2,NULL),
('a4444444-4444-4444-8444-444444444444','11111111-1111-4111-8111-111111111111','2099-01-01','P','owner running','2099-01-01T00:00:00Z',NULL,0,'running','timer',1,NULL),
('a5555555-5555-4555-8555-555555555555','11111111-1111-4111-8111-111111111111','2099-01-01','P','owner version','2099-01-01T00:00:00Z','2099-01-01T01:00:00Z',3600,'completed','manual',3,now());
INSERT INTO private.weekly_planner_v2_work_log_segments(work_log_id,user_id,started_at,ended_at) VALUES
('a1111111-1111-4111-8111-111111111111','11111111-1111-4111-8111-111111111111','2099-01-01T00:00:00Z','2099-01-01T00:30:00Z'),
('a1111111-1111-4111-8111-111111111111','11111111-1111-4111-8111-111111111111','2099-01-01T00:30:00Z','2099-01-01T01:00:00Z'),
('a2222222-2222-4222-8222-222222222222','22222222-2222-4222-8222-222222222222','2099-01-01T00:00:00Z','2099-01-01T01:00:00Z');

CREATE OR REPLACE FUNCTION pg_temp.expect_error(label text, stmt text) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  BEGIN EXECUTE stmt; EXCEPTION WHEN OTHERS THEN RAISE NOTICE 'PASS %: %',label,SQLERRM; RETURN; END;
  RAISE EXCEPTION 'FAIL %: unexpectedly succeeded',label;
END $$;

SET ROLE authenticated;
SELECT set_config('app.current_user_id','11111111-1111-4111-8111-111111111111',false);
SELECT pg_temp.expect_error('other user', $$SELECT api.v2_work_log_permanent_delete('a2222222-2222-4222-8222-222222222222',2)$$);
SELECT pg_temp.expect_error('undeleted', $$SELECT api.v2_work_log_permanent_delete('a3333333-3333-4333-8333-333333333333',2)$$);
SELECT pg_temp.expect_error('running', $$SELECT api.v2_work_log_permanent_delete('a4444444-4444-4444-8444-444444444444',1)$$);
SELECT pg_temp.expect_error('nonexistent', $$SELECT api.v2_work_log_permanent_delete('a9999999-9999-4999-8999-999999999999',1)$$);
SELECT pg_temp.expect_error('version mismatch', $$SELECT api.v2_work_log_permanent_delete('a5555555-5555-4555-8555-555555555555',2)$$);
-- direct table DELETE of undeleted row must affect 0 rows under RLS
DO $$DECLARE n int;BEGIN DELETE FROM private.weekly_planner_v2_work_logs WHERE id='a3333333-3333-4333-8333-333333333333';GET DIAGNOSTICS n=ROW_COUNT;IF n<>0 THEN RAISE EXCEPTION 'FAIL direct undeleted delete %',n;END IF;RAISE NOTICE 'PASS direct undeleted delete blocked rows=0';END $$;
-- success
SELECT api.v2_work_log_permanent_delete('a1111111-1111-4111-8111-111111111111',4) AS success_result;
RESET ROLE;
DO $$BEGIN
 IF EXISTS(SELECT 1 FROM private.weekly_planner_v2_work_logs WHERE id='a1111111-1111-4111-8111-111111111111') THEN RAISE EXCEPTION 'FAIL parent remains';END IF;
 IF EXISTS(SELECT 1 FROM private.weekly_planner_v2_work_log_segments WHERE work_log_id='a1111111-1111-4111-8111-111111111111') THEN RAISE EXCEPTION 'FAIL segments remain';END IF;
 IF (SELECT count(*) FROM private.weekly_planner_v2_work_logs WHERE id IN ('a2222222-2222-4222-8222-222222222222','a3333333-3333-4333-8333-333333333333','a4444444-4444-4444-8444-444444444444','a5555555-5555-4555-8555-555555555555'))<>4 THEN RAISE EXCEPTION 'FAIL protected rows changed';END IF;
 RAISE NOTICE 'PASS owner deleted parent+segments cascade; protected rows remain';
END $$;
SET ROLE anon;
SELECT pg_temp.expect_error('anon execute', $$SELECT api.v2_work_log_permanent_delete('a5555555-5555-4555-8555-555555555555',3)$$);
RESET ROLE;
SELECT 'DB_TEST_PASS' AS result;
