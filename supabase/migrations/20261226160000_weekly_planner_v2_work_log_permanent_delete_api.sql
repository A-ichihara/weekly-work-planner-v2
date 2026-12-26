-- V2 work log permanent delete API
-- Apply only after ChatGPT review and explicit approval.
-- This migration intentionally does not delete any existing rows.

GRANT DELETE ON private.weekly_planner_v2_work_logs TO authenticated;
GRANT DELETE ON private.weekly_planner_v2_work_log_segments TO authenticated;

DROP POLICY IF EXISTS v2_logs_delete_deleted_owner
ON private.weekly_planner_v2_work_logs;
CREATE POLICY v2_logs_delete_deleted_owner
ON private.weekly_planner_v2_work_logs FOR DELETE TO authenticated
USING (
    (SELECT auth.uid()) = user_id
    AND timer_status = 'completed'
    AND deleted_at IS NOT NULL
);

DROP POLICY IF EXISTS v2_segments_delete_deleted_owner
ON private.weekly_planner_v2_work_log_segments;
CREATE POLICY v2_segments_delete_deleted_owner
ON private.weekly_planner_v2_work_log_segments FOR DELETE TO authenticated
USING (
    (SELECT auth.uid()) = user_id
    AND EXISTS (
        SELECT 1
        FROM private.weekly_planner_v2_work_logs l
        WHERE l.id = work_log_id
          AND l.user_id = (SELECT auth.uid())
          AND l.timer_status = 'completed'
          AND l.deleted_at IS NOT NULL
    )
);

CREATE OR REPLACE FUNCTION api.v2_work_log_permanent_delete(
    p_work_log_id uuid,
    p_expected_version integer
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
    v_user_id uuid := auth.uid();
    v_log private.weekly_planner_v2_work_logs%ROWTYPE;
    v_deleted_count integer;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'authentication_required' USING ERRCODE = '28000';
    END IF;

    IF p_work_log_id IS NULL OR p_expected_version IS NULL OR p_expected_version < 1 THEN
        RAISE EXCEPTION 'invalid_work_log_permanent_delete_input' USING ERRCODE = '22023';
    END IF;

    SELECT * INTO v_log
    FROM private.weekly_planner_v2_work_logs
    WHERE id = p_work_log_id AND user_id = v_user_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'work_log_not_found_or_not_owned' USING ERRCODE = '42501';
    END IF;

    IF v_log.timer_status <> 'completed' OR v_log.deleted_at IS NULL THEN
        RAISE EXCEPTION 'only_deleted_completed_work_logs_can_be_permanently_deleted'
            USING ERRCODE = '22023';
    END IF;

    IF v_log.version <> p_expected_version THEN
        RAISE EXCEPTION 'work_log_version_conflict' USING ERRCODE = '40001';
    END IF;

    DELETE FROM private.weekly_planner_v2_work_logs
    WHERE id = p_work_log_id
      AND user_id = v_user_id
      AND timer_status = 'completed'
      AND deleted_at IS NOT NULL
      AND version = p_expected_version;

    GET DIAGNOSTICS v_deleted_count = ROW_COUNT;
    IF v_deleted_count <> 1 THEN
        RAISE EXCEPTION 'work_log_permanent_delete_failed' USING ERRCODE = '40001';
    END IF;

    RETURN pg_catalog.jsonb_build_object(
        'work_log_id', p_work_log_id,
        'permanently_deleted', true
    );
END;
$$;

REVOKE ALL ON FUNCTION api.v2_work_log_permanent_delete(uuid, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION api.v2_work_log_permanent_delete(uuid, integer) TO authenticated;
