CREATE OR REPLACE FUNCTION api.v2_work_log_soft_delete(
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
    v_now timestamptz := pg_catalog.clock_timestamp();
    v_new_version integer;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'authentication_required' USING ERRCODE = '28000';
    END IF;

    IF p_work_log_id IS NULL OR p_expected_version IS NULL OR p_expected_version < 1 THEN
        RAISE EXCEPTION 'invalid_work_log_delete_input' USING ERRCODE = '22023';
    END IF;

    SELECT * INTO v_log
    FROM private.weekly_planner_v2_work_logs
    WHERE id = p_work_log_id AND user_id = v_user_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'work_log_not_found_or_not_owned' USING ERRCODE = '42501';
    END IF;

    IF v_log.timer_status <> 'completed' OR v_log.deleted_at IS NOT NULL THEN
        RAISE EXCEPTION 'only_non_deleted_completed_work_logs_can_be_deleted' USING ERRCODE = '22023';
    END IF;

    IF v_log.version <> p_expected_version THEN
        RAISE EXCEPTION 'work_log_version_conflict' USING ERRCODE = '40001';
    END IF;

    UPDATE private.weekly_planner_v2_work_logs
    SET deleted_at = v_now,
        version = version + 1,
        updated_at = v_now
    WHERE id = p_work_log_id AND user_id = v_user_id
    RETURNING version INTO v_new_version;

    RETURN pg_catalog.jsonb_build_object(
        'work_log_id', p_work_log_id,
        'deleted', true,
        'deleted_at', v_now,
        'version', v_new_version
    );
END;
$$;

CREATE OR REPLACE FUNCTION api.v2_work_log_restore(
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
    v_now timestamptz := pg_catalog.clock_timestamp();
    v_new_version integer;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'authentication_required' USING ERRCODE = '28000';
    END IF;

    IF p_work_log_id IS NULL OR p_expected_version IS NULL OR p_expected_version < 1 THEN
        RAISE EXCEPTION 'invalid_work_log_restore_input' USING ERRCODE = '22023';
    END IF;

    SELECT * INTO v_log
    FROM private.weekly_planner_v2_work_logs
    WHERE id = p_work_log_id AND user_id = v_user_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'work_log_not_found_or_not_owned' USING ERRCODE = '42501';
    END IF;

    IF v_log.timer_status <> 'completed' OR v_log.deleted_at IS NULL THEN
        RAISE EXCEPTION 'only_deleted_completed_work_logs_can_be_restored' USING ERRCODE = '22023';
    END IF;

    IF v_log.version <> p_expected_version THEN
        RAISE EXCEPTION 'work_log_version_conflict' USING ERRCODE = '40001';
    END IF;

    UPDATE private.weekly_planner_v2_work_logs
    SET deleted_at = NULL,
        version = version + 1,
        updated_at = v_now
    WHERE id = p_work_log_id AND user_id = v_user_id
    RETURNING version INTO v_new_version;

    RETURN pg_catalog.jsonb_build_object(
        'work_log_id', p_work_log_id,
        'restored', true,
        'version', v_new_version
    );
END;
$$;

REVOKE ALL ON FUNCTION api.v2_work_log_soft_delete(uuid, integer) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION api.v2_work_log_restore(uuid, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION api.v2_work_log_soft_delete(uuid, integer) TO authenticated;
GRANT EXECUTE ON FUNCTION api.v2_work_log_restore(uuid, integer) TO authenticated;