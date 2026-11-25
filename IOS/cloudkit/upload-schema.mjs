// Uploads schema.ckdb to the Development environment of the app's iCloud
// container, with Apple's CKTool JS (the Node version of Xcode's cktool), so
// no Mac is needed. Production is then one button in CloudKit Console.
//
//   cd IOS/cloudkit && npm install
//   export CLOUDKIT_MANAGEMENT_TOKEN=...   # CloudKit Console › Settings › Tokens
//   node upload-schema.mjs check            # does Apple accept the file?
//   node upload-schema.mjs upload           # saves the current schema, then uploads
//
// The token is never written to disk by this script; don't commit it.

import { readFile, writeFile } from "node:fs/promises";
// Both packages are CommonJS: import the whole module, then pick.
import cktool from "@apple/cktool.database";
import cktoolNode from "@apple/cktool.target.nodejs";

const { CKEnvironment, PromisesApi } = cktool;
const { createConfiguration, File } = cktoolNode;

const TEAM_ID = process.env.APPLE_TEAM_ID ?? "6N552YY277";
const CONTAINER_ID = process.env.CLOUDKIT_CONTAINER ?? "iCloud.com.playground.tracker";
const SCHEMA = new URL("./schema.ckdb", import.meta.url);

const mode = process.argv[2];
if (mode !== "check" && mode !== "upload") {
  console.error("usage: node upload-schema.mjs check|upload");
  process.exit(2);
}
const token = process.env.CLOUDKIT_MANAGEMENT_TOKEN;
if (!token) {
  console.error(
    "CLOUDKIT_MANAGEMENT_TOKEN is not set. Make one in CloudKit Console " +
      "(icloud.developer.apple.com) › Settings › Tokens › Management Token.",
  );
  process.exit(2);
}

const api = new PromisesApi({
  configuration: createConfiguration(),
  security: { ManagementTokenAuth: token },
});
const where = {
  teamId: TEAM_ID,
  containerId: CONTAINER_ID,
  environment: CKEnvironment.DEVELOPMENT,
};
const schemaFile = async () =>
  new File([await readFile(SCHEMA)], "schema.ckdb", { type: "text/plain" });

function explain(error) {
  // CKTool JS errors carry the server's answer; print what helps.
  const body = error?.result ?? error?.response ?? error;
  console.error(typeof body === "string" ? body : JSON.stringify(body, null, 2));
  process.exit(1);
}

try {
  const validation = await api.validateSchema({ ...where, file: await schemaFile() });
  const { isValid, errorMessage } = validation.result;
  if (!isValid) {
    console.error(`Apple rejected schema.ckdb: ${errorMessage}`);
    process.exit(1);
  }
  console.log(`schema.ckdb is valid for ${CONTAINER_ID} (Development).`);
  if (mode === "check") process.exit(0);

  // Keep what is there now, in case it has to be looked at or put back.
  const current = await api.exportSchema(where);
  const saved = `schema-before-upload-${new Date().toISOString().slice(0, 19).replace(/:/g, "")}.ckdb`;
  await writeFile(new URL(`./${saved}`, import.meta.url), await current.result.text());
  console.log(`Current Development schema saved to cloudkit/${saved}`);

  await api.importSchema({ ...where, file: await schemaFile() });
  console.log(
    "Uploaded. Next: CloudKit Console › this container › Deploy Schema Changes " +
      "(Development → Production), so TestFlight and App Store builds can sync.",
  );
} catch (error) {
  explain(error);
}
