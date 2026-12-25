# offline_kit_supabase integration tests

Runs `SupabaseSyncAdapter` against a local Supabase stack (Docker). The
schema comes from `packages/offline_kit_supabase/sql/setup.sql` (linked
as the first migration), plus a test-only check constraint used to test
rejected pushes.

They cover two-device sync, updates and deletes, last-write-wins in both
orders, the server-side "older push never overwrites" rule, `serverWins`,
Row Level Security between users, rejected changes, pushes made before
sign-in, a server outage and paging through 1200 documents.

## Run

```bash
# Docker must be running (Docker Desktop, or `colima start`)
cd integration/supabase_test
supabase start -x realtime,storage-api,imgproxy,mailpit,postgres-meta,studio,edge-runtime,logflare,vector,supavisor

eval "$(supabase status -o env | sed -n 's/^API_URL=/export SUPABASE_URL=/p; s/^ANON_KEY=/export SUPABASE_ANON_KEY=/p')"
flutter test

supabase stop
```

The outage test stops and restarts the `supabase_kong_offline_kit_test`
container, so the `docker` command must be available.
