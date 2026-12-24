CREATE OR REPLACE FUNCTION api.v2_timer_start(
    p_project_name text, p_work_description text, p_work_date date,
    p_request_id uuid, p_task_id uuid DEFAULT NULL
)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path = ''
AS $$
DECLARE
    v_user_id uuid := auth.uid();
    v_now timestamptz := pg_catalog.clock_timestamp();
    v_log_id uuid;
    v_existing private.weekly_planner_v2_work_logs%ROWTYPE;
BEGIN
    IF v_user_id IS NULL THEN RAISE EXCEPTION 'authentication_required' USING ERRCODE='28000'; END IF;
    IF p_request_id IS NULL OR p_work_date IS NULL
       OR p_project_name IS NULL OR pg_catalog.length(pg_catalog.btrim(p_project_name))=0
       OR p_work_description IS NULL OR pg_catalog.length(pg_catalog.btrim(p_work_description))=0 THEN
        RAISE EXCEPTION 'invalid_timer_input' USING ERRCODE='22023';
    END IF;

    SELECT * INTO v_existing FROM private.weekly_planner_v2_work_logs
    WHERE user_id=v_user_id AND request_id=p_request_id;
    IF FOUND THEN
        IF v_existing.project_name IS DISTINCT FROM pg_catalog.btrim(p_project_name)
           OR v_existing.work_description IS DISTINCT FROM pg_catalog.btrim(p_work_description)
           OR v_existing.work_date IS DISTINCT FROM p_work_date
           OR v_existing.task_id IS DISTINCT FROM p_task_id THEN
            RAISE EXCEPTION 'idempotency_key_payload_mismatch' USING ERRCODE='22023';
        END IF;
        RETURN pg_catalog.jsonb_build_object('work_log_id',v_existing.id,'timer_status',v_existing.timer_status,
            'version',v_existing.version,'started_at',v_existing.started_at,
            'actual_seconds',v_existing.actual_seconds,'replayed',true);
    END IF;

    IF p_task_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM private.weekly_planner_v2_tasks
        WHERE id=p_task_id AND created_by_user_id=v_user_id
    ) THEN RAISE EXCEPTION 'task_not_found_or_not_owned' USING ERRCODE='42501'; END IF;

    INSERT INTO private.weekly_planner_v2_work_logs(
        user_id,task_id,request_id,work_date,project_name,work_description,started_at,timer_status,input_method
    ) VALUES (
        v_user_id,p_task_id,p_request_id,p_work_date,pg_catalog.btrim(p_project_name),
        pg_catalog.btrim(p_work_description),v_now,'running','timer'
    )
    ON CONFLICT (user_id,request_id) WHERE request_id IS NOT NULL DO NOTHING
    RETURNING id INTO v_log_id;

    IF v_log_id IS NULL THEN
        SELECT * INTO v_existing FROM private.weekly_planner_v2_work_logs
        WHERE user_id=v_user_id AND request_id=p_request_id;
        IF NOT FOUND THEN RAISE EXCEPTION 'timer_start_conflict_retry' USING ERRCODE='40001'; END IF;
        IF v_existing.project_name IS DISTINCT FROM pg_catalog.btrim(p_project_name)
           OR v_existing.work_description IS DISTINCT FROM pg_catalog.btrim(p_work_description)
           OR v_existing.work_date IS DISTINCT FROM p_work_date
           OR v_existing.task_id IS DISTINCT FROM p_task_id THEN
            RAISE EXCEPTION 'idempotency_key_payload_mismatch' USING ERRCODE='22023';
        END IF;
        RETURN pg_catalog.jsonb_build_object('work_log_id',v_existing.id,'timer_status',v_existing.timer_status,
            'version',v_existing.version,'started_at',v_existing.started_at,
            'actual_seconds',v_existing.actual_seconds,'replayed',true);
    END IF;

    INSERT INTO private.weekly_planner_v2_work_log_segments(work_log_id,user_id,started_at)
    VALUES(v_log_id,v_user_id,v_now);

    RETURN pg_catalog.jsonb_build_object('work_log_id',v_log_id,'timer_status','running',
        'version',1,'started_at',v_now,'actual_seconds',0,'replayed',false);
EXCEPTION WHEN unique_violation THEN
    RAISE EXCEPTION 'active_timer_already_exists' USING ERRCODE='23505';
END;
$$;

CREATE OR REPLACE FUNCTION api.v2_timer_transition(
    p_action text, p_work_log_id uuid, p_expected_version integer
)
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path = ''
AS $$
DECLARE
    v_user_id uuid := auth.uid();
    v_log private.weekly_planner_v2_work_logs%ROWTYPE;
    v_open_id uuid;
    v_now timestamptz := pg_catalog.clock_timestamp();
    v_seconds bigint;
    v_new_status text;
BEGIN
    IF v_user_id IS NULL THEN RAISE EXCEPTION 'authentication_required' USING ERRCODE='28000'; END IF;
    IF p_action NOT IN ('pause','resume','stop','cancel') THEN
        RAISE EXCEPTION 'invalid_timer_action' USING ERRCODE='22023';
    END IF;
    SELECT * INTO v_log FROM private.weekly_planner_v2_work_logs
    WHERE id=p_work_log_id AND user_id=v_user_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'timer_not_found' USING ERRCODE='P0002'; END IF;
    IF v_log.version IS DISTINCT FROM p_expected_version THEN
        RAISE EXCEPTION 'stale_timer_version' USING ERRCODE='40001';
    END IF;
    SELECT id INTO v_open_id FROM private.weekly_planner_v2_work_log_segments
    WHERE work_log_id=p_work_log_id AND user_id=v_user_id AND ended_at IS NULL FOR UPDATE;

    IF p_action='resume' THEN
        IF v_log.timer_status<>'paused' THEN RAISE EXCEPTION 'timer_not_paused' USING ERRCODE='22023'; END IF;
        IF v_open_id IS NOT NULL THEN RAISE EXCEPTION 'paused_timer_has_open_segment' USING ERRCODE='23514'; END IF;
        INSERT INTO private.weekly_planner_v2_work_log_segments(work_log_id,user_id,started_at)
        VALUES(p_work_log_id,v_user_id,v_now);
        v_new_status := 'running';
    ELSE
        IF v_log.timer_status NOT IN ('running','paused') THEN RAISE EXCEPTION 'timer_not_active' USING ERRCODE='22023'; END IF;
        IF v_log.timer_status='running' THEN
            IF v_open_id IS NULL THEN RAISE EXCEPTION 'running_timer_open_segment_missing' USING ERRCODE='23514'; END IF;
            UPDATE private.weekly_planner_v2_work_log_segments SET ended_at=v_now WHERE id=v_open_id;
        ELSIF v_open_id IS NOT NULL THEN
            RAISE EXCEPTION 'paused_timer_has_open_segment' USING ERRCODE='23514';
        END IF;
        SELECT pg_catalog.floor(coalesce(pg_catalog.sum(extract(epoch FROM (ended_at-started_at))),0))::bigint
        INTO v_seconds
        FROM private.weekly_planner_v2_work_log_segments
        WHERE work_log_id=p_work_log_id AND user_id=v_user_id AND ended_at IS NOT NULL;
        IF p_action='pause' THEN v_new_status:='paused';
        ELSIF p_action='stop' THEN v_new_status:='completed';
        ELSE v_new_status:='cancelled'; END IF;
        UPDATE private.weekly_planner_v2_work_logs
        SET timer_status=v_new_status,
            ended_at=CASE WHEN v_new_status IN ('completed','cancelled') THEN v_now ELSE NULL END,
            actual_seconds=v_seconds,version=version+1,updated_at=v_now
        WHERE id=p_work_log_id AND user_id=v_user_id RETURNING * INTO v_log;
        RETURN pg_catalog.jsonb_build_object('work_log_id',v_log.id,'timer_status',v_log.timer_status,
            'version',v_log.version,'started_at',v_log.started_at,'ended_at',v_log.ended_at,
            'actual_seconds',v_log.actual_seconds);
    END IF;
    UPDATE private.weekly_planner_v2_work_logs
    SET timer_status=v_new_status,version=version+1,updated_at=v_now
    WHERE id=p_work_log_id AND user_id=v_user_id RETURNING * INTO v_log;
    RETURN pg_catalog.jsonb_build_object('work_log_id',v_log.id,'timer_status',v_log.timer_status,
        'version',v_log.version,'actual_seconds',v_log.actual_seconds,'updated_at',v_log.updated_at);
END;
$$;

CREATE OR REPLACE FUNCTION api.v2_timer_get_active()
RETURNS jsonb LANGUAGE plpgsql SECURITY INVOKER SET search_path = ''
AS $$
DECLARE
    v_user_id uuid := auth.uid();
    v_log private.weekly_planner_v2_work_logs%ROWTYPE;
    v_now timestamptz := pg_catalog.clock_timestamp();
    v_open_count integer;
    v_elapsed bigint;
    v_segments jsonb;
    v_bad_overlap boolean;
BEGIN
    IF v_user_id IS NULL THEN RAISE EXCEPTION 'authentication_required' USING ERRCODE='28000'; END IF;
    SELECT * INTO v_log FROM private.weekly_planner_v2_work_logs
    WHERE user_id=v_user_id AND timer_status IN ('running','paused') FOR SHARE;
    IF NOT FOUND THEN RETURN pg_catalog.jsonb_build_object('active',NULL,'server_now',v_now); END IF;
    SELECT pg_catalog.count(*) FILTER (WHERE ended_at IS NULL)::integer INTO v_open_count
    FROM private.weekly_planner_v2_work_log_segments
    WHERE work_log_id=v_log.id AND user_id=v_user_id;
    IF (v_log.timer_status='running' AND v_open_count<>1)
       OR (v_log.timer_status='paused' AND v_open_count<>0) THEN
        RAISE EXCEPTION 'timer_segment_state_inconsistent' USING ERRCODE='23514';
    END IF;
    SELECT EXISTS (
        SELECT 1 FROM (
            SELECT started_at,pg_catalog.lag(ended_at) OVER (ORDER BY started_at,id) AS prev_end
            FROM private.weekly_planner_v2_work_log_segments
            WHERE work_log_id=v_log.id AND user_id=v_user_id
        ) q WHERE (prev_end IS NULL AND started_at<>v_log.started_at) OR prev_end>started_at
    ) INTO v_bad_overlap;
    IF v_bad_overlap THEN RAISE EXCEPTION 'timer_segments_overlap_or_invalid_order' USING ERRCODE='23514'; END IF;
    SELECT pg_catalog.floor(coalesce(pg_catalog.sum(extract(epoch FROM (coalesce(ended_at,v_now)-started_at))),0))::bigint
    INTO v_elapsed
    FROM private.weekly_planner_v2_work_log_segments
    WHERE work_log_id=v_log.id AND user_id=v_user_id;
    SELECT coalesce(pg_catalog.jsonb_agg(
        pg_catalog.jsonb_build_object('id',id,'started_at',started_at,'ended_at',ended_at)
        ORDER BY started_at,id
    ),'[]'::jsonb) INTO v_segments
    FROM private.weekly_planner_v2_work_log_segments
    WHERE work_log_id=v_log.id AND user_id=v_user_id;
    RETURN pg_catalog.jsonb_build_object('active',pg_catalog.jsonb_build_object(
        'work_log_id',v_log.id,'project_name',v_log.project_name,'work_description',v_log.work_description,
        'work_date',v_log.work_date,'timer_status',v_log.timer_status,'version',v_log.version,
        'started_at',v_log.started_at,'actual_seconds',v_log.actual_seconds,
        'elapsed_seconds',v_elapsed,'segments',v_segments
    ),'server_now',v_now);
END;
$$;

REVOKE ALL ON FUNCTION api.v2_timer_start(text,text,date,uuid,uuid) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION api.v2_timer_transition(text,uuid,integer) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION api.v2_timer_get_active() FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION api.v2_timer_start(text,text,date,uuid,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION api.v2_timer_transition(text,uuid,integer) TO authenticated;
GRANT EXECUTE ON FUNCTION api.v2_timer_get_active() TO authenticated;
