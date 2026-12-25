# offline_kit_supabase

[Supabase](https://supabase.com) / Postgres sync adapter for [offline_kit](https://pub.dev/packages/offline_kit).

- Each user's data is protected by Row Level Security.
- Pushes are last-write-wins on the server, so an older change never overwrites a newer one.
- Pulls use a server-side sequence, so no write is skipped, even when transactions commit out of order.
- Invalid changes (constraint or permission errors) are reported per document; the rest of the batch is still stored.

## Setup

1. Add the packages:

   ```bash
   flutter pub add offline_kit offline_kit_supabase supabase_flutter
   ```

   and the encryption block from the [offline_kit README](https://pub.dev/packages/offline_kit#install) to your `pubspec.yaml`.

2. Run [`sql/setup.sql`](https://github.com/Fayziddin2000/offline_kit/blob/main/packages/offline_kit_supabase/sql/setup.sql) once in the Supabase SQL editor. It creates:
   - the `offline_records` table;
   - the RLS policy;
   - the sequence trigger;
   - the `offline_kit_push` function.

3. Open the kit after the user has signed in:

   ```dart
   import 'package:offline_kit/offline_kit.dart';
   import 'package:offline_kit_supabase/offline_kit_supabase.dart';
   import 'package:supabase_flutter/supabase_flutter.dart';

   final kit = await OfflineKit.open(
     adapter: SupabaseSyncAdapter(Supabase.instance.client),
     syncCollections: {'todos', 'notes'},
   );
   ```

   Call `kit.clearAll()` and `kit.close()` on sign-out.

   Writes made before sign-in (for example when the app starts offline) are
   kept: without a session the adapter throws
   `SupabaseSignInRequiredException`, sync is retried later, and the queued
   changes are pushed once the user signs in.

## Sharing data between users

`setup.sql` scopes every row to `auth.uid()`. To share a collection, for example within a team, change the `using` / `with check` expressions of the policy and the `user_id` value in `offline_kit_push` to match your access model.

## Options

| Parameter | Default | Meaning |
|---|---|---|
| `table` | `offline_records` | Table name, if you renamed it |
| `pushFunction` | `offline_kit_push` | Push function name, if you renamed it |
| `seqOverlap` | `1000` | Sequence numbers re-read at the start of each sync, to catch out-of-order commits |
| `requireSignIn` | `true` | Wait for a signed-in user before syncing. Set to `false` only if your own policies allow anonymous access |

## Testing

The adapter and `setup.sql` are tested against a local Supabase stack:
see [integration/supabase_test](https://github.com/Fayziddin2000/offline_kit/tree/main/integration/supabase_test).

## License

MIT
