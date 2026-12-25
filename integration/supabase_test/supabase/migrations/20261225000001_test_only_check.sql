-- Test only: a constraint the server always enforces, to test rejected
-- pushes (one invalid change must not block the valid ones).
alter table public.offline_records
  add constraint offline_records_no_forbidden
  check (coalesce(data->>'title', '') <> 'FORBIDDEN');
