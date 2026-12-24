CREATE SCHEMA IF NOT EXISTS private;
CREATE SCHEMA IF NOT EXISTS api;

REVOKE ALL ON SCHEMA private FROM PUBLIC, anon;
REVOKE ALL ON SCHEMA api FROM PUBLIC, anon;
GRANT USAGE ON SCHEMA private TO authenticated;
GRANT USAGE ON SCHEMA api TO authenticated;

CREATE TABLE private.weekly_planner_v2_tasks (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    created_by_user_id UUID NOT NULL DEFAULT auth.uid()
        REFERENCES auth.users(id) ON DELETE CASCADE,
    project_name TEXT NOT NULL,
    description TEXT NOT NULL,
    start_date DATE NOT NULL,
    end_date DATE NOT NULL,
    planned_start TIME,
    planned_end TIME,
    planned_daily_times JSONB NOT NULL DEFAULT '{}'::jsonb,
    completed BOOLEAN NOT NULL DEFAULT FALSE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT v2_tasks_date_order CHECK (end_date >= start_date),
    CONSTRAINT v2_tasks_daily_times_object CHECK (jsonb_typeof(planned_daily_times) = 'object'),
    CONSTRAINT v2_tasks_project_name_nonempty CHECK (length(trim(project_name)) > 0),
    CONSTRAINT v2_tasks_description_nonempty CHECK (length(trim(description)) > 0)
);

CREATE TABLE private.weekly_planner_v2_work_logs (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    user_id UUID NOT NULL DEFAULT auth.uid()
        REFERENCES auth.users(id) ON DELETE CASCADE,
    task_id UUID REFERENCES private.weekly_planner_v2_tasks(id) ON DELETE SET NULL,
    request_id UUID,
    work_date DATE NOT NULL,
    project_name TEXT NOT NULL,
    work_description TEXT NOT NULL,
    memo TEXT,
    started_at TIMESTAMPTZ NOT NULL,
    ended_at TIMESTAMPTZ,
    actual_seconds BIGINT NOT NULL DEFAULT 0,
    timer_status TEXT NOT NULL,
    input_method TEXT NOT NULL,
    version INTEGER NOT NULL DEFAULT 1,
    deleted_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT v2_logs_id_user_unique UNIQUE (id, user_id),
    CONSTRAINT v2_logs_seconds_nonnegative CHECK (actual_seconds >= 0),
    CONSTRAINT v2_logs_version_positive CHECK (version >= 1),
    CONSTRAINT v2_logs_timer_status CHECK (timer_status IN ('running','paused','completed','cancelled')),
    CONSTRAINT v2_logs_input_method CHECK (input_method IN ('timer','manual','muse')),
    CONSTRAINT v2_logs_end_after_start CHECK (ended_at IS NULL OR ended_at >= started_at),
    CONSTRAINT v2_logs_terminal_timestamps CHECK (
      (timer_status IN ('running','paused') AND ended_at IS NULL)
      OR (timer_status IN ('completed','cancelled') AND ended_at IS NOT NULL)
    ),
    CONSTRAINT v2_logs_non_timer_completed CHECK (input_method = 'timer' OR timer_status = 'completed'),
    CONSTRAINT v2_logs_cancelled_timer_only CHECK (timer_status <> 'cancelled' OR input_method = 'timer'),
    CONSTRAINT v2_logs_deleted_completed_only CHECK (deleted_at IS NULL OR timer_status = 'completed'),
    CONSTRAINT v2_logs_project_nonempty CHECK (length(trim(project_name)) > 0),
    CONSTRAINT v2_logs_description_nonempty CHECK (length(trim(work_description)) > 0)
);

CREATE TABLE private.weekly_planner_v2_work_log_segments (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    work_log_id UUID NOT NULL,
    user_id UUID NOT NULL,
    started_at TIMESTAMPTZ NOT NULL,
    ended_at TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT v2_segments_parent_user_fk
      FOREIGN KEY (work_log_id, user_id)
      REFERENCES private.weekly_planner_v2_work_logs(id, user_id)
      ON DELETE CASCADE,
    CONSTRAINT v2_segments_end_after_start CHECK (ended_at IS NULL OR ended_at >= started_at)
);

CREATE INDEX idx_v2_tasks_creator_dates
ON private.weekly_planner_v2_tasks(created_by_user_id, start_date, end_date);
CREATE INDEX idx_v2_logs_active_user_date
ON private.weekly_planner_v2_work_logs(user_id, work_date)
WHERE deleted_at IS NULL;
CREATE INDEX idx_v2_logs_trash
ON private.weekly_planner_v2_work_logs(user_id, deleted_at)
WHERE deleted_at IS NOT NULL;
CREATE INDEX idx_v2_segments_log_started
ON private.weekly_planner_v2_work_log_segments(work_log_id, started_at);

CREATE UNIQUE INDEX uq_v2_one_incomplete_timer
ON private.weekly_planner_v2_work_logs(user_id)
WHERE timer_status IN ('running', 'paused');
CREATE UNIQUE INDEX uq_v2_one_open_segment
ON private.weekly_planner_v2_work_log_segments(work_log_id)
WHERE ended_at IS NULL;
CREATE UNIQUE INDEX uq_v2_logs_request
ON private.weekly_planner_v2_work_logs(user_id, request_id)
WHERE request_id IS NOT NULL;

REVOKE ALL ON ALL TABLES IN SCHEMA private FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE
ON private.weekly_planner_v2_tasks TO authenticated;
GRANT SELECT, INSERT, UPDATE
ON private.weekly_planner_v2_work_logs TO authenticated;
GRANT SELECT, INSERT, UPDATE
ON private.weekly_planner_v2_work_log_segments TO authenticated;

ALTER TABLE private.weekly_planner_v2_tasks ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.weekly_planner_v2_work_logs ENABLE ROW LEVEL SECURITY;
ALTER TABLE private.weekly_planner_v2_work_log_segments ENABLE ROW LEVEL SECURITY;

CREATE POLICY v2_tasks_select_owner
ON private.weekly_planner_v2_tasks FOR SELECT TO authenticated
USING ((SELECT auth.uid()) = created_by_user_id);
CREATE POLICY v2_tasks_insert_owner
ON private.weekly_planner_v2_tasks FOR INSERT TO authenticated
WITH CHECK ((SELECT auth.uid()) = created_by_user_id);
CREATE POLICY v2_tasks_update_owner
ON private.weekly_planner_v2_tasks FOR UPDATE TO authenticated
USING ((SELECT auth.uid()) = created_by_user_id)
WITH CHECK ((SELECT auth.uid()) = created_by_user_id);
CREATE POLICY v2_tasks_delete_owner
ON private.weekly_planner_v2_tasks FOR DELETE TO authenticated
USING ((SELECT auth.uid()) = created_by_user_id);

CREATE POLICY v2_logs_select_owner
ON private.weekly_planner_v2_work_logs FOR SELECT TO authenticated
USING ((SELECT auth.uid()) = user_id);
CREATE POLICY v2_logs_insert_owner
ON private.weekly_planner_v2_work_logs FOR INSERT TO authenticated
WITH CHECK ((SELECT auth.uid()) = user_id);
CREATE POLICY v2_logs_update_owner
ON private.weekly_planner_v2_work_logs FOR UPDATE TO authenticated
USING ((SELECT auth.uid()) = user_id)
WITH CHECK ((SELECT auth.uid()) = user_id);

CREATE POLICY v2_segments_select_owner
ON private.weekly_planner_v2_work_log_segments FOR SELECT TO authenticated
USING ((SELECT auth.uid()) = user_id);
CREATE POLICY v2_segments_insert_owner
ON private.weekly_planner_v2_work_log_segments FOR INSERT TO authenticated
WITH CHECK ((SELECT auth.uid()) = user_id);
CREATE POLICY v2_segments_update_owner
ON private.weekly_planner_v2_work_log_segments FOR UPDATE TO authenticated
USING ((SELECT auth.uid()) = user_id)
WITH CHECK ((SELECT auth.uid()) = user_id);
