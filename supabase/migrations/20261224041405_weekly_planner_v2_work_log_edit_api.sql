CREATE OR REPLACE FUNCTION api.v2_work_log_update_completed(
    p_work_log_id uuid,
    p_expected_version integer,
    p_project_name text,
    p_work_description text,
    p_work_date date,
    p_memo text,
    p_task_id uuid,
    p_segments jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_user_id uuid := auth.uid();
    v_log private.weekly_planner_v2_work_logs%ROWTYPE;
    v_count integer;
    v_started_at timestamptz;
    v_ended_at timestamptz;
    v_actual_seconds bigint;
    v_has_invalid boolean;
    v_has_overlap boolean;
    v_now timestamptz := pg_catalog.clock_timestamp();
    v_new_version integer;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'authentication_required' USING ERRCODE = '28000';
    END IF;

    IF p_work_log_id IS NULL OR p_expected_version IS NULL
       OR p_expected_version < 1
       OR p_work_date IS NULL
       OR p_project_name IS NULL OR pg_catalog.length(pg_catalog.btrim(p_project_name)) = 0
       OR p_work_description IS NULL OR pg_catalog.length(pg_catalog.btrim(p_work_description)) = 0
       OR p_segments IS NULL OR pg_catalog.jsonb_typeof(p_segments) <> 'array'
       OR pg_catalog.jsonb_array_length(p_segments) = 0 THEN
        RAISE EXCEPTION 'invalid_work_log_update_input' USING ERRCODE = '22023';
    END IF;

    SELECT * INTO v_log
    FROM private.weekly_planner_v2_work_logs
    WHERE id = p_work_log_id AND user_id = v_user_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'work_log_not_found_or_not_owned' USING ERRCODE = '42501';
    END IF;

    IF v_log.timer_status <> 'completed' OR v_log.deleted_at IS NOT NULL THEN
        RAISE EXCEPTION 'only_active_completed_work_logs_can_be_edited' USING ERRCODE = '22023';
    END IF;

    IF v_log.version <> p_expected_version THEN
        RAISE EXCEPTION 'work_log_version_conflict' USING ERRCODE = '40001';
    END IF;

    SELECT
        pg_catalog.count(*)::integer,
        pg_catalog.min(s.started_at),
        pg_catalog.max(s.ended_at),
        pg_catalog.floor(coalesce(
            pg_catalog.sum(extract(epoch FROM (s.ended_at - s.started_at))), 0
        ))::bigint,
        pg_catalog.bool_or(
            s.started_at IS NULL OR s.ended_at IS NULL
            OR NOT pg_catalog.isfinite(s.started_at)
            OR NOT pg_catalog.isfinite(s.ended_at)
            OR s.ended_at <= s.started_at
        )
    INTO v_count, v_started_at, v_ended_at, v_actual_seconds, v_has_invalid
    FROM pg_catalog.jsonb_to_recordset(p_segments)
        AS s(started_at timestamptz, ended_at timestamptz);

    IF v_count <> pg_catalog.jsonb_array_length(p_segments)
       OR v_count = 0 OR v_has_invalid IS DISTINCT FROM false THEN
        RAISE EXCEPTION 'invalid_work_log_update_segments' USING ERRCODE = '22023';
    END IF;

    SELECT EXISTS (
        SELECT 1
        FROM (
            SELECT
                s.started_at,
                pg_catalog.lag(s.ended_at) OVER (ORDER BY s.started_at, s.ended_at) AS previous_end
            FROM pg_catalog.jsonb_to_recordset(p_segments)
                AS s(started_at timestamptz, ended_at timestamptz)
        ) ordered_segments
        WHERE ordered_segments.previous_end > ordered_segments.started_at
    )
    INTO v_has_overlap;

    IF v_has_overlap THEN
        RAISE EXCEPTION 'work_log_update_segments_overlap' USING ERRCODE = '22023';
    END IF;

    IF p_task_id IS NOT NULL AND NOT EXISTS (
        SELECT 1
        FROM private.weekly_planner_v2_tasks t
        WHERE t.id = p_task_id AND t.created_by_user_id = v_user_id
    ) THEN
        RAISE EXCEPTION 'task_not_found_or_not_owned' USING ERRCODE = '42501';
    END IF;

    UPDATE private.weekly_planner_v2_work_logs
    SET task_id = p_task_id,
        work_date = p_work_date,
        project_name = pg_catalog.btrim(p_project_name),
        work_description = pg_catalog.btrim(p_work_description),
        memo = p_memo,
        started_at = v_started_at,
        ended_at = v_ended_at,
        actual_seconds = v_actual_seconds,
        version = version + 1,
        updated_at = v_now
    WHERE id = p_work_log_id AND user_id = v_user_id
    RETURNING version INTO v_new_version;

    DELETE FROM private.weekly_planner_v2_work_log_segments
    WHERE work_log_id = p_work_log_id AND user_id = v_user_id;

    INSERT INTO private.weekly_planner_v2_work_log_segments (
        work_log_id, user_id, started_at, ended_at
    )
    SELECT p_work_log_id, v_user_id, s.started_at, s.ended_at
    FROM pg_catalog.jsonb_to_recordset(p_segments)
        AS s(started_at timestamptz, ended_at timestamptz)
    ORDER BY s.started_at, s.ended_at;

    RETURN pg_catalog.jsonb_build_object(
        'work_log_id', p_work_log_id,
        'timer_status', 'completed',
        'input_method', v_log.input_method,
        'version', v_new_version,
        'started_at', v_started_at,
        'ended_at', v_ended_at,
        'actual_seconds', v_actual_seconds,
        'segment_count', v_count,
        'updated', true
    );
END;
$$;

REVOKE ALL ON FUNCTION api.v2_work_log_update_completed(uuid, integer, text, text, date, text, uuid, jsonb)
FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION api.v2_work_log_update_completed(uuid, integer, text, text, date, text, uuid, jsonb)
TO authenticated;
