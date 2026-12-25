-- offline_kit: Supabase setup. Run once in the SQL editor.
-- Each user only sees their own records (Row Level Security).

create sequence if not exists public.offline_records_seq;

create table if not exists public.offline_records (
  user_id    uuid    not null default auth.uid() references auth.users on delete cascade,
  collection text    not null,
  id         text    not null,
  data       jsonb   not null default '{}'::jsonb,
  updated_at bigint  not null,              -- client clock, used for last-write-wins
  deleted    boolean not null default false,
  seq        bigint  not null default nextval('public.offline_records_seq'), -- pull cursor
  primary key (user_id, collection, id)
);

create index if not exists offline_records_pull
  on public.offline_records (user_id, collection, seq);

-- Every insert/update gets a new sequence number, so pulls never miss a write.
create or replace function public.offline_records_bump_seq()
returns trigger language plpgsql as $$
begin
  new.seq := nextval('public.offline_records_seq');
  return new;
end $$;

drop trigger if exists offline_records_bump_seq on public.offline_records;
create trigger offline_records_bump_seq
  before insert or update on public.offline_records
  for each row execute function public.offline_records_bump_seq();

alter table public.offline_records enable row level security;

drop policy if exists "own records" on public.offline_records;
create policy "own records" on public.offline_records
  for all to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid());

-- Push: stores a change only if it is not older than the stored version.
-- security invoker => the RLS policy above still applies.
create or replace function public.offline_kit_push(changes jsonb)
returns void language sql security invoker set search_path = '' as $$
  insert into public.offline_records as r (user_id, collection, id, data, updated_at, deleted)
  select auth.uid(),
         c->>'collection',
         c->>'id',
         coalesce(c->'data', '{}'::jsonb),
         (c->>'updatedAt')::bigint,
         coalesce((c->>'deleted')::boolean, false)
  from jsonb_array_elements(changes) as c
  on conflict (user_id, collection, id) do update
    set data = excluded.data,
        updated_at = excluded.updated_at,
        deleted = excluded.deleted
    where r.updated_at <= excluded.updated_at;
$$;

revoke all on function public.offline_kit_push(jsonb) from public, anon;
grant execute on function public.offline_kit_push(jsonb) to authenticated;
