CREATE OR REPLACE FUNCTION api.v2_work_log_create_manual(
    p_project_name text,
    p_work_description text,
    p_work_date date,
    p_memo text,
    p_task_id uuid,
    p_request_id uuid,
    p_segments jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
    v_user_id uuid := auth.uid();
    v_existing private.weekly_planner_v2_work_logs%ROWTYPE;
    v_now timestamptz := pg_catalog.clock_timestamp();
    v_count integer;
    v_started_at timestamptz;
    v_ended_at timestamptz;
    v_actual_seconds bigint;
    v_has_invalid boolean;
    v_has_overlap boolean;
    v_canonical_segments jsonb;
    v_existing_segments jsonb;
    v_log_id uuid;
    v_version integer;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'authentication_required' USING ERRCODE = '28000';
    END IF;

    IF p_request_id IS NULL
       OR p_work_date IS NULL
       OR p_project_name IS NULL OR pg_catalog.length(pg_catalog.btrim(p_project_name)) = 0
       OR p_work_description IS NULL OR pg_catalog.length(pg_catalog.btrim(p_work_description)) = 0
       OR p_segments IS NULL OR pg_catalog.jsonb_typeof(p_segments) <> 'array'
       OR pg_catalog.jsonb_array_length(p_segments) = 0 THEN
        RAISE EXCEPTION 'invalid_manual_work_log_input' USING ERRCODE = '22023';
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
        ),
        pg_catalog.jsonb_agg(
            pg_catalog.jsonb_build_object(
                'started_at', s.started_at,
                'ended_at', s.ended_at
            ) ORDER BY s.started_at
        )
    INTO v_count, v_started_at, v_ended_at, v_actual_seconds, v_has_invalid, v_canonical_segments
    FROM pg_catalog.jsonb_to_recordset(p_segments)
        AS s(started_at timestamptz, ended_at timestamptz);

    IF v_count <> pg_catalog.jsonb_array_length(p_segments)
       OR v_count = 0 OR v_has_invalid IS DISTINCT FROM false THEN
        RAISE EXCEPTION 'invalid_manual_work_log_segments' USING ERRCODE = '22023';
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
        RAISE EXCEPTION 'manual_work_log_segments_overlap' USING ERRCODE = '22023';
    END IF;

    SELECT * INTO v_existing
    FROM private.weekly_planner_v2_work_logs
    WHERE user_id = v_user_id AND request_id = p_request_id;

    IF FOUND THEN
        SELECT coalesce(
            pg_catalog.jsonb_agg(
                pg_catalog.jsonb_build_object(
                    'started_at', seg.started_at,
                    'ended_at', seg.ended_at
                ) ORDER BY seg.started_at
            ), '[]'::jsonb
        )
        INTO v_existing_segments
        FROM private.weekly_planner_v2_work_log_segments seg
        WHERE seg.work_log_id = v_existing.id AND seg.user_id = v_user_id;

        IF v_existing.input_method <> 'manual'
           OR v_existing.project_name IS DISTINCT FROM pg_catalog.btrim(p_project_name)
           OR v_existing.work_description IS DISTINCT FROM pg_catalog.btrim(p_work_description)
           OR v_existing.work_date IS DISTINCT FROM p_work_date
           OR v_existing.memo IS DISTINCT FROM p_memo
           OR v_existing.task_id IS DISTINCT FROM p_task_id
           OR v_existing.started_at IS DISTINCT FROM v_started_at
           OR v_existing.ended_at IS DISTINCT FROM v_ended_at
           OR v_existing.actual_seconds IS DISTINCT FROM v_actual_seconds
           OR v_existing_segments IS DISTINCT FROM v_canonical_segments THEN
            RAISE EXCEPTION 'idempotency_key_payload_mismatch' USING ERRCODE = '22023';
        END IF;

        RETURN pg_catalog.jsonb_build_object(
            'work_log_id', v_existing.id,
            'timer_status', v_existing.timer_status,
            'input_method', v_existing.input_method,
            'version', v_existing.version,
            'started_at', v_existing.started_at,
            'ended_at', v_existing.ended_at,
            'actual_seconds', v_existing.actual_seconds,
            'replayed', true
        );
    END IF;

    IF p_task_id IS NOT NULL AND NOT EXISTS (
        SELECT 1
        FROM private.weekly_planner_v2_tasks t
        WHERE t.id = p_task_id AND t.created_by_user_id = v_user_id
    ) THEN
        RAISE EXCEPTION 'task_not_found_or_not_owned' USING ERRCODE = '42501';
    END IF;

    INSERT INTO private.weekly_planner_v2_work_logs (
        user_id, task_id, request_id, work_date, project_name,
        work_description, memo, started_at, ended_at,
        actual_seconds, timer_status, input_method, version,
        created_at, updated_at
    )
    VALUES (
        v_user_id, p_task_id, p_request_id, p_work_date,
        pg_catalog.btrim(p_project_name), pg_catalog.btrim(p_work_description),
        p_memo, v_started_at, v_ended_at,
        v_actual_seconds, 'completed', 'manual', 1,
        v_now, v_now
    )
    ON CONFLICT (user_id, request_id) WHERE request_id IS NOT NULL
    DO NOTHING
    RETURNING id, version INTO v_log_id, v_version;

    IF v_log_id IS NULL THEN
        RAISE EXCEPTION 'manual_work_log_request_conflict_retry' USING ERRCODE = '40001';
    END IF;

    INSERT INTO private.weekly_planner_v2_work_log_segments (
        work_log_id, user_id, started_at, ended_at
    )
    SELECT v_log_id, v_user_id, s.started_at, s.ended_at
    FROM pg_catalog.jsonb_to_recordset(p_segments)
        AS s(started_at timestamptz, ended_at timestamptz)
    ORDER BY s.started_at, s.ended_at;

    RETURN pg_catalog.jsonb_build_object(
        'work_log_id', v_log_id,
        'timer_status', 'completed',
        'input_method', 'manual',
        'version', v_version,
        'started_at', v_started_at,
        'ended_at', v_ended_at,
        'actual_seconds', v_actual_seconds,
        'segment_count', v_count,
        'replayed', false
    );
END;
$$;

REVOKE ALL ON FUNCTION api.v2_work_log_create_manual(text, text, date, text, uuid, uuid, jsonb)
FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION api.v2_work_log_create_manual(text, text, date, text, uuid, uuid, jsonb)
TO authenticated;
