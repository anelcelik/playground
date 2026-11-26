# iCloud schema

Family sync stores four kinds of records in the iCloud container
`iCloud.com.playground.tracker`: `PlaygroundEntry` (a visit), `FamilyConfig`
(names and tags), `PlaygroundPlan` and `PlaygroundPlanLog` (a plan and how
each day went). `schema.ckdb` lists them with every field the app writes.

TestFlight and App Store builds use iCloud's **production** environment,
which never creates record types by itself. Until this schema is deployed
there, sync fails on those builds. Setting it up, once (and again whenever a
field is added):

1. CloudKit Console (icloud.developer.apple.com) → the container →
   **Settings → Tokens → Management Token** → create one, copy it.
2. Upload to Development (Linux is fine; this uses Apple's CKTool JS):

   ```sh
   cd IOS/cloudkit
   npm install
   export CLOUDKIT_MANAGEMENT_TOKEN='<the token>'
   node upload-schema.mjs check    # Apple validates the file
   node upload-schema.mjs upload   # saves the old schema, uploads the new one
   ```

3. CloudKit Console → the container → **Deploy Schema Changes**
   (Development → Production) → Deploy.

Fields can be added later. A field or type that is already in production
can't be removed: Apple refuses such a schema.

`cloudkit.share` is the system type for the family invitation. It is in
the file (added 2026-11-26), with the type and field names in quotes because
they contain dots. Without it in production, inviting fails on TestFlight
and App Store builds, and the app only says "Sharing couldn't be opened".
