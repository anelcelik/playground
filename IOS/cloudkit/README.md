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

Not in the file: `cloudkit.share`, the system type for the family
invitation. It can't be written in this format. If inviting someone fails on
TestFlight with an error about the `cloudkit.share` type, run a Development
build once (see the go-live checklist), tap Invite there, and deploy again.
