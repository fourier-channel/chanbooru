#!/usr/bin/env node
// The creator-data canary's sender (CreatorCanaryAlert; coordinator #1785,
// approved #1800). Runs on the serving box as fourier-guide, started by
// fourier-creator-canary.path whenever the booru spools an alert and by its
// timer every few minutes for retries. For each <id>.json in the spool it
// sends the text to the creator as Fourier-chan, through her own hub socket,
// in one DM per creator; then writes receipts/<id>.json with the event id and
// deletes the text (condition 1: the spool holds the text only until sent).
// The booru reads the receipt and marks the alert sent.
//
// A send that fails leaves the text where it is and writes a receipt naming
// why, so the booru shows the reason; the next run tries again, and the unsent
// lamp counts the alert once it is 15 minutes old. Nothing is queued here and
// nothing is dropped.
//
// THE LAMP'S READING (#1979). After every run, sent or not, it writes
// unsent.json beside STATE_FILE, mode 0644, counts only: the booru's count of
// alerts unsent past 15 minutes (count.json, which the booru writes into the
// spool every minute: this user cannot reach the database) and its own count
// of spool files that old. The coherence lamp reads that file, so the observer
// holds neither the docker group nor this user's socket.
//
// Usage: node send.mjs SPOOL_DIR STATE_FILE [HUB_CLIENT_JS] [SOCKET]
/* global process, console */
import fs from "node:fs";
import path from "node:path";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";

const MXID = /^@[a-z0-9._=/+-]+:[A-Za-z0-9.-]+(:[0-9]+)?$/;
const ALERT_FILE = /^([1-9][0-9]*)\.json$/;
const DM_NAME = "Alerts about your posts and gallery";
// CreatorCanaryAlert::LATE; and how old the booru's count may be (it writes
// one a minute) before the reading says it cannot vouch for the rows.
const LATE_MS = 15 * 60_000;
const COUNT_FRESH_MS = 5 * 60_000;

// Written whole under a dot name, then renamed into place.
function writeAtomically(file, data, mode = 0o644) {
  const partial = path.join(path.dirname(file), `.${path.basename(file)}.tmp`);
  fs.rmSync(partial, { force: true });
  fs.writeFileSync(partial, data, { mode });
  fs.renameSync(partial, file);
}

function readState(file) {
  try {
    return JSON.parse(fs.readFileSync(file, "utf8"));
  } catch (err) {
    if (err.code === "ENOENT") return {};
    throw err;
  }
}

// The creator's alerts DM, opened once and kept. Reused while they are in it
// or have not yet answered its invite (one joined member, never joined); a
// new one once they have left it, or when the guide is no longer in it.
async function roomFor(hub, rooms, statePath, mxid) {
  const known = rooms[mxid];
  if (known) {
    let count;
    try {
      count = await hub.joinedMemberCount(known.room);
    } catch {
      count = 0; // the guide is no longer in it
    }
    if (count >= 2) {
      if (!known.joined) {
        known.joined = true;
        writeAtomically(statePath, JSON.stringify(rooms), 0o600);
      }
      return known.room;
    }
    if (count === 1 && !known.joined) return known.room;
  }

  const made = await hub.createRoom({ invite: [mxid], is_direct: true, preset: "trusted_private_chat", name: DM_NAME });
  if (!made?.room_id) throw new Error("the hub made no room: its answer carried no room_id");
  rooms[mxid] = { room: made.room_id, joined: false };
  writeAtomically(statePath, JSON.stringify(rooms), 0o600);
  return made.room_id;
}

/**
 * Send every alert in `spool`.
 * @param {{spool: string, state: string, hub: object, log?: (line: string) => void}} opts
 */
export async function sendSpool({ spool, state, hub, log = (line) => console.error(line) }) {
  const receipts = path.join(spool, "receipts");
  const rooms = readState(state);
  const names = fs.readdirSync(spool).filter((name) => ALERT_FILE.test(name)).sort((a, b) => parseInt(a, 10) - parseInt(b, 10));

  for (const name of names) {
    const id = parseInt(name, 10);
    const file = path.join(spool, name);
    const receipt = (fields) => writeAtomically(path.join(receipts, `${id}.json`), JSON.stringify({ id, ...fields }));
    let alert;
    try {
      alert = JSON.parse(fs.readFileSync(file, "utf8"));
    } catch (err) {
      log(`creator canary: ${name} cannot be read (${err.message}); left in place`);
      continue;
    }
    const wrong = alert.id !== id ? "its id is not its name" : !MXID.test(alert.to ?? "") ? "its to is not a Matrix ID" : !(typeof alert.body === "string" && alert.body.length > 0) ? "it has no body" : null;
    if (wrong) {
      const reason = `${name} is not an alert the booru wrote: ${wrong}`;
      log(`creator canary: ${reason}; left in place`);
      receipt({ error: reason });
      continue;
    }

    try {
      const room = await roomFor(hub, rooms, state, alert.to);
      // One transaction id per alert: a run that dies between the send and
      // the receipt sends again, and the homeserver keeps one message.
      const sent = await hub.say(room, alert.body, `creator-canary-${id}`);
      if (!sent?.event_id) throw new Error("the hub answered with no event id, so nothing says the message landed");
      receipt({ event_id: sent.event_id });
      fs.unlinkSync(file);
    } catch (err) {
      log(`creator canary: alert ${id} not sent: ${err.message}`);
      receipt({ error: err.message });
    }
  }
}

/**
 * Write the unsent lamp's reading to `status`: exit 0 nothing late, 1 some
 * alert or spool file late, 2 the rows cannot be vouched for.
 * @param {{spool: string, status: string, now?: number}} opts
 */
export function writeStatus({ spool, status, now = Date.now() }) {
  let files = null;
  let problem = null;
  try {
    files = fs.readdirSync(spool).filter((name) => ALERT_FILE.test(name) && fs.statSync(path.join(spool, name)).mtimeMs <= now - LATE_MS).length;
  } catch (err) {
    problem = `the spool cannot be read (${err.message})`;
  }
  let alerts = null;
  if (!problem) {
    try {
      const count = JSON.parse(fs.readFileSync(path.join(spool, "count.json"), "utf8"));
      const age = now - count.counted_at * 1000;
      if (!Number.isInteger(count.late_alerts)) problem = "the booru's count.json holds no late_alerts";
      else if (age > COUNT_FRESH_MS) problem = `the booru last counted ${Math.floor(age / 60_000)} minutes ago; its clockwork counts every minute`;
      else alerts = count.late_alerts;
    } catch (err) {
      problem = `no count from the booru (${err.code ?? err.message}); its clockwork writes count.json every minute`;
    }
  }
  const exit = problem ? 2 : alerts + files > 0 ? 1 : 0;
  const line = problem ? `unread: ${problem}` : `unsent past 15 minutes: ${alerts} alerts, ${files} spool files`;
  writeAtomically(status, JSON.stringify({ checked_at: Math.floor(now / 1000), exit, alerts, spool_files: files, line }), 0o644);
}

// Run as a program by the unit; imported by the tests.
if (process.argv[1] && fileURLToPath(import.meta.url) === fs.realpathSync(process.argv[1])) {
  const [spool, state, clientJs = "/opt/fourier/hub/client.js", socket = "/run/fourier-hub/guide.sock"] = process.argv.slice(2);
  if (!spool || !state) {
    console.error("usage: send.mjs SPOOL_DIR STATE_FILE [HUB_CLIENT_JS] [SOCKET]");
    process.exit(2);
  }
  const { HubClient } = createRequire(import.meta.url)(clientJs);
  const hub = new HubClient({ socket });
  try {
    await sendSpool({ spool, state, hub });
  } finally {
    hub.close();
    writeStatus({ spool, status: path.join(path.dirname(state), "unsent.json") });
  }
}
