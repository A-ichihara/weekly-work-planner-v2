create or replace function api.v2_work_logs_aggregate(
  p_from date default null,
  p_to date default null
)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_user_id uuid;
  v_from_ts timestamptz;
  v_to_ts timestamptz;
  v_result jsonb;
begin
  v_user_id := auth.uid();
  if v_user_id is null then
    raise exception using errcode = '42501', message = 'Authentication required';
  end if;

  if p_from is not null and p_to is not null and p_from > p_to then
    raise exception using errcode = '22023', message = 'p_from must be on or before p_to';
  end if;

  v_from_ts := case when p_from is null then null
    else (p_from::timestamp at time zone 'Asia/Tokyo') end;
  v_to_ts := case when p_to is null then null
    else ((p_to + 1)::timestamp at time zone 'Asia/Tokyo') end;

  with eligible_logs as (
    select l.id, l.user_id, l.project_name, l.work_description
    from private.weekly_planner_v2_work_logs l
    where l.user_id = v_user_id
      and l.timer_status = 'completed'
      and l.deleted_at is null
  ),
  clipped_segments as (
    select
      l.id as work_log_id,
      l.project_name,
      l.work_description,
      s.started_at,
      s.ended_at
    from eligible_logs l
    join private.weekly_planner_v2_work_log_segments s
      on s.work_log_id = l.id and s.user_id = l.user_id
    where s.ended_at is not null
      and (v_from_ts is null or s.ended_at > v_from_ts)
      and (v_to_ts is null or s.started_at < v_to_ts)
  ),
  daily_slices as (
    select
      c.work_log_id,
      c.project_name,
      c.work_description,
      d.local_day::date as work_day,
      greatest(c.started_at, d.local_day::date::timestamp at time zone 'Asia/Tokyo') as slice_start,
      least(c.ended_at, (d.local_day::date + 1)::timestamp at time zone 'Asia/Tokyo') as slice_end
    from clipped_segments c
    cross join lateral generate_series(
      (c.started_at at time zone 'Asia/Tokyo')::date::timestamp,
      ((c.ended_at - interval '1 microsecond') at time zone 'Asia/Tokyo')::date::timestamp,
      interval '1 day'
    ) as d(local_day)
    where greatest(c.started_at, d.local_day::date::timestamp at time zone 'Asia/Tokyo')
          < least(c.ended_at, (d.local_day::date + 1)::timestamp at time zone 'Asia/Tokyo')
  ),
  bounded_slices as (
    select
      work_log_id,
      project_name,
      work_description,
      work_day,
      greatest(slice_start, coalesce(v_from_ts, slice_start)) as slice_start,
      least(slice_end, coalesce(v_to_ts, slice_end)) as slice_end
    from daily_slices
  ),
  totals as (
    select
      coalesce(floor(sum(extract(epoch from (slice_end - slice_start))))::bigint, 0) as total_seconds,
      count(distinct work_log_id)::bigint as log_count
    from bounded_slices
  ),
  monthly as (
    select date_trunc('month', work_day)::date as month,
      floor(sum(extract(epoch from (slice_end - slice_start))))::bigint as total_seconds,
      count(distinct work_log_id)::bigint as log_count
    from bounded_slices
    group by 1
    order by 1
  ),
  daily as (
    select work_day,
      floor(sum(extract(epoch from (slice_end - slice_start))))::bigint as total_seconds,
      count(distinct work_log_id)::bigint as log_count
    from bounded_slices
    group by work_day
    order by work_day
  ),
  projects as (
    select coalesce(project_name, '') as project_name,
      floor(sum(extract(epoch from (slice_end - slice_start))))::bigint as total_seconds,
      count(distinct work_log_id)::bigint as log_count
    from bounded_slices
    group by coalesce(project_name, '')
    order by total_seconds desc, project_name
  ),
  descriptions as (
    select coalesce(work_description, '') as work_description,
      floor(sum(extract(epoch from (slice_end - slice_start))))::bigint as total_seconds,
      count(distinct work_log_id)::bigint as log_count
    from bounded_slices
    group by coalesce(work_description, '')
    order by total_seconds desc, work_description
  )
  select jsonb_build_object(
    'timezone', 'Asia/Tokyo',
    'from', p_from,
    'to', p_to,
    'totals', (select jsonb_build_object('total_seconds', total_seconds, 'log_count', log_count) from totals),
    'monthly', coalesce((select jsonb_agg(jsonb_build_object('month', month, 'total_seconds', total_seconds, 'log_count', log_count) order by month) from monthly), '[]'::jsonb),
    'daily', coalesce((select jsonb_agg(jsonb_build_object('work_date', work_day, 'total_seconds', total_seconds, 'log_count', log_count) order by work_day) from daily), '[]'::jsonb),
    'projects', coalesce((select jsonb_agg(jsonb_build_object('project_name', project_name, 'total_seconds', total_seconds, 'log_count', log_count) order by total_seconds desc, project_name) from projects), '[]'::jsonb),
    'descriptions', coalesce((select jsonb_agg(jsonb_build_object('work_description', work_description, 'total_seconds', total_seconds, 'log_count', log_count) order by total_seconds desc, work_description) from descriptions), '[]'::jsonb)
  ) into v_result;

  return v_result;
end;
$$;

revoke all on function api.v2_work_logs_aggregate(date, date) from public;
revoke all on function api.v2_work_logs_aggregate(date, date) from anon;
grant execute on function api.v2_work_logs_aggregate(date, date) to authenticated;
