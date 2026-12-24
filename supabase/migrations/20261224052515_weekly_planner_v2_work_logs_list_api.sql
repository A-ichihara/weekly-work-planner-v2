CREATE OR REPLACE FUNCTION api.v2_work_logs_list(
    p_from date DEFAULT NULL,
    p_to date DEFAULT NULL,
    p_include_deleted boolean DEFAULT false,
    p_limit integer DEFAULT 50,
    p_offset integer DEFAULT 0
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
    v_user_id uuid := auth.uid();
    v_total_count bigint;
    v_items jsonb;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'authentication_required' USING ERRCODE = '28000';
    END IF;

    IF p_from IS NOT NULL AND p_to IS NOT NULL AND p_from > p_to THEN
        RAISE EXCEPTION 'invalid_work_date_range' USING ERRCODE = '22023';
    END IF;

    IF p_limit IS NULL OR p_limit < 1 OR p_limit > 100
       OR p_offset IS NULL OR p_offset < 0 THEN
        RAISE EXCEPTION 'invalid_pagination' USING ERRCODE = '22023';
    END IF;

    SELECT pg_catalog.count(*)
    INTO v_total_count
    FROM private.weekly_planner_v2_work_logs l
    WHERE l.user_id = v_user_id
      AND ((p_include_deleted AND l.deleted_at IS NOT NULL)
        OR (NOT p_include_deleted AND l.deleted_at IS NULL))
      AND (p_from IS NULL OR l.work_date >= p_from)
      AND (p_to IS NULL OR l.work_date <= p_to);

    SELECT coalesce(
        pg_catalog.jsonb_agg(q.item ORDER BY q.work_date DESC, q.created_at DESC),
        '[]'::jsonb
    )
    INTO v_items
    FROM (
        SELECT
            l.work_date,
            l.created_at,
            pg_catalog.jsonb_build_object(
                'id', l.id,
                'task_id', l.task_id,
                'work_date', l.work_date,
                'project_name', l.project_name,
                'work_description', l.work_description,
                'memo', l.memo,
                'started_at', l.started_at,
                'ended_at', l.ended_at,
                'actual_seconds', l.actual_seconds,
                'timer_status', l.timer_status,
                'input_method', l.input_method,
                'version', l.version,
                'deleted_at', l.deleted_at,
                'created_at', l.created_at,
                'updated_at', l.updated_at,
                'segments', (
                    SELECT coalesce(
                        pg_catalog.jsonb_agg(
                            pg_catalog.jsonb_build_object(
                                'id', s.id,
                                'started_at', s.started_at,
                                'ended_at', s.ended_at
                            ) ORDER BY s.started_at, s.ended_at
                        ),
                        '[]'::jsonb
                    )
                    FROM private.weekly_planner_v2_work_log_segments s
                    WHERE s.work_log_id = l.id AND s.user_id = v_user_id
                )
            ) AS item
        FROM private.weekly_planner_v2_work_logs l
        WHERE l.user_id = v_user_id
          AND ((p_include_deleted AND l.deleted_at IS NOT NULL)
            OR (NOT p_include_deleted AND l.deleted_at IS NULL))
          AND (p_from IS NULL OR l.work_date >= p_from)
          AND (p_to IS NULL OR l.work_date <= p_to)
        ORDER BY l.work_date DESC, l.created_at DESC
        LIMIT p_limit OFFSET p_offset
    ) q;

    RETURN pg_catalog.jsonb_build_object(
        'items', v_items,
        'total_count', v_total_count,
        'limit', p_limit,
        'offset', p_offset,
        'include_deleted', p_include_deleted
    );
END;
$$;

REVOKE ALL ON FUNCTION api.v2_work_logs_list(date, date, boolean, integer, integer)
FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION api.v2_work_logs_list(date, date, boolean, integer, integer)
TO authenticated;