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
// WHAT IT WILL SAY, AND TO WHOM. Anything that can write the spool can put a
// file there, so the sender does not trust the file: it sends only to an
// account on SERVER, only a body that is one of the texts its profile
// carries (PROFILES below, each the exact shape of a text its writer makes),
// with no link, address or domain name in it, and at most HOURLY_LIMIT sends
// an hour. A file that fails is left in place with a receipt saying why, so
// the writer's page shows it and the unsent lamp counts it; nothing is sent
// in its place and nothing is dropped. A writer that changes the wording of
// one of its texts changes the shape here in the same change.
//
// PROFILES. "canary" drains the booru's spool (CreatorCanaryAlert, in a DM
// named for posts and gallery). "login-help" drains fourier-auth's spool of
// notices to an account's owner that Login Help acted on their account
// (login-help.js), in a DM of its own; the booru keeps no count of those, so
// its lamp reading counts spool files alone.
//
// Usage: node send.mjs SPOOL_DIR STATE_FILE [HUB_CLIENT_JS] [SOCKET] --profile canary|login-help --server NAME
/* global process, console */
import fs from "node:fs";
import path from "node:path";
import { createRequire } from "node:module";
import { fileURLToPath } from "node:url";

const MXID = /^@[a-z0-9._=/+-]+:[A-Za-z0-9.-]+(:[0-9]+)?$/;
const ALERT_FILE = /^([1-9][0-9]*)\.json$/;
export const HOURLY_LIMIT = 120;
const HOUR_MS = 60 * 60_000;
const MAX_BODY = 1000;

// The pieces the texts are built from. NAME is a booru user name, which the
// writer leaves out ("An admin opened ...") when this file would refuse it;
// TIME is CreatorCanaryAlert.say_time; WHEN is login-help.js's time.
const NAME = String.raw`[^\s,]{1,64}`;
const MONTHS = "January|February|March|April|May|June|July|August|September|October|November|December";
const TIME = String.raw`\d\d:\d\d UTC on \d{1,2} (?:${MONTHS})`;
const WHEN = String.raw`\d\d:\d\d UTC on \d{1,2} (?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) \d{4}`;
// CreatorGallery.handover_words: what a replaced gallery carried over.
const CARRIED = String.raw`\d+ (?:claim on a creator tags?|original characters?|groups?|group members?|post with its own audiences?|person you let in or keep outs?|blog messages?|Tuner channels?)`;
const whole = (source) => new RegExp(`^${source}$`, "u");

export const PROFILES = {
  canary: {
    dmName: "Alerts about your posts and gallery",
    writer: "the booru",
    txn: "creator-canary-",
    counted: true,
    shapes: [
      whole(String.raw`An admin(?:, ${NAME},)? opened your post #\d+, which you hid from them, at ${TIME}\. Admins may open a hidden post; each time one does, it is logged and I tell you\.`),
      whole(String.raw`An admin(?:, ${NAME},)? opened your gallery's editor at ${TIME}\. Nothing was changed by opening it; I'll tell you if anything is\.`),
      // What was changed is the booru's own phrase, which can carry a group
      // label; the rules every body passes still hold for it.
      whole(String.raw`An admin(?:, ${NAME},)? changed your gallery at ${TIME}: they .{1,600}\.`),
      whole(String.raw`This is the test you asked for at ${TIME}\. If you can read it, alerts about your posts and gallery reach you\.`),
      whole(String.raw`Before you claimed your gallery, while it was held, admins opened it (?:once|\d+ times) to set it up and made \d+ changes?\. Each is in the booru's log\.`),
      whole(String.raw`You replaced your gallery with the one held for you; it keeps your gallery's address\. Carried over: (?:nothing else|${CARRIED}(?:(?:, | and |, and )${CARRIED})*), and (?:the address [a-z0-9._=\/-]+|its address)\. Gone with the old page: its look and title(?:, \d+ bands? of chosen posts,)? and its view counts\.`),
    ],
  },
  "login-help": {
    dmName: "Alerts about your account",
    writer: "fourier-auth",
    txn: "login-notice-",
    counted: false,
    shapes: [
      whole(String.raw`Login Help: an admin approved a password reset link for your account at ${WHEN}\. It works once, within \d+ hours\. If this was not you, tell an admin now\.`),
      whole(String.raw`Login Help: the password reset link for your account was used at ${WHEN}; your password was changed(?: and you were signed out everywhere)?\. If this was not you, tell an admin now\.`),
    ],
  },
};

// Control characters, line breaks, and the marks that turn text around.
const CONTROL = /[\p{Cc}\u200e\u200f\u2028-\u202e\u2066-\u2069]/u;
const LINK = /:\/\/|www\.|@/iu;
const DOMAIN = /(?:^|[^\p{L}\p{N}_-])[\p{L}\p{N}-]+(?:\.[\p{L}\p{N}-]+)*\.[A-Za-z]{2,}(?![\p{L}\p{N}])/u;

// Why this body may not be sent, or null.
export function bodyRefusal(body, shapes) {
  if (!(typeof body === "string" && body.length > 0)) return "it has no body";
  if (body.length > MAX_BODY) return `its body is longer than ${MAX_BODY} characters`;
  if (CONTROL.test(body)) return "its body holds a control character or a line break";
  if (LINK.test(body) || DOMAIN.test(body)) return "its body carries a link, an address or a domain name";
  if (!shapes.some((shape) => shape.test(body))) return "its body is not one of the texts this sender carries";
  return null;
}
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
async function roomFor(hub, rooms, statePath, mxid, dmName) {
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

  const made = await hub.createRoom({ invite: [mxid], is_direct: true, preset: "trusted_private_chat", name: dmName });
  if (!made?.room_id) throw new Error("the hub made no room: its answer carried no room_id");
  rooms[mxid] = { room: made.room_id, joined: false };
  writeAtomically(statePath, JSON.stringify(rooms), 0o600);
  return made.room_id;
}

/**
 * Send every alert in `spool` that `profile` carries to an account on `server`.
 * @param {{spool: string, state: string, hub: object, server: string, profile: string, now?: () => number, log?: (line: string) => void}} opts
 */
export async function sendSpool({ spool, state, hub, server, profile, now = Date.now, log = (line) => console.error(line) }) {
  if (!server) throw new Error("no server: pass --server, the homeserver whose accounts this sender may message");
  const kind = Object.hasOwn(PROFILES, profile ?? "") ? PROFILES[profile] : null;
  if (!kind) throw new Error(`no profile ${JSON.stringify(profile)}: pass --profile ${Object.keys(PROFILES).join(" or ")}`);
  const receipts = path.join(spool, "receipts");
  // Checked before anything is sent: a receipt that cannot be written after a
  // send leaves the alert in place, and the next run would send it again.
  // The sender never makes the folder, so the spool's owner can sweep it.
  try {
    if (!fs.statSync(receipts).isDirectory()) throw new Error("it is not a folder");
    fs.accessSync(receipts, fs.constants.W_OK | fs.constants.X_OK);
  } catch (err) {
    throw new Error(`${receipts} cannot take receipts (${err.code ?? err.message}), so nothing was sent. Fix: make receipts/ inside the spool with the spool's own owner, group and mode, writable by this user`, { cause: err });
  }
  const rooms = readState(state);
  // Send times in the last hour, kept beside the room map across runs.
  const budgetFile = path.join(path.dirname(state), "budget.json");
  let sends = (readState(budgetFile).sends ?? []).filter((at) => Number.isFinite(at) && at > now() - HOUR_MS);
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
    const wrong = alert.id !== id ? "its id is not its name"
      : !MXID.test(alert.to ?? "") ? "its to is not a Matrix ID"
      : !alert.to.endsWith(`:${server}`) ? `its to is not an account on ${server}`
      : bodyRefusal(alert.body, kind.shapes);
    if (wrong) {
      const reason = `${name} is not a ${profile} alert ${kind.writer} wrote: ${wrong}`;
      log(`creator canary: ${reason}; left in place`);
      receipt({ error: reason });
      continue;
    }

    sends = sends.filter((at) => at > now() - HOUR_MS);
    if (sends.length >= HOURLY_LIMIT) {
      receipt({ error: `waiting: Fourier-chan sends at most ${HOURLY_LIMIT} of these an hour; it goes out once the hour allows` });
      continue;
    }
    // Counted before the send, so a homeserver that keeps failing is not
    // asked more often than the limit either.
    sends.push(now());
    writeAtomically(budgetFile, JSON.stringify({ sends }), 0o600);

    try {
      const room = await roomFor(hub, rooms, state, alert.to, kind.dmName);
      // One transaction id per alert: a run that dies between the send and
      // the receipt sends again, and the homeserver keeps one message.
      const sent = await hub.say(room, alert.body, `${kind.txn}${id}`);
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
 * @param {{spool: string, status: string, profile: string, now?: number}} opts
 */
export function writeStatus({ spool, status, profile, now = Date.now() }) {
  let files = null;
  let problem = null;
  try {
    files = fs.readdirSync(spool).filter((name) => ALERT_FILE.test(name) && fs.statSync(path.join(spool, name)).mtimeMs <= now - LATE_MS).length;
  } catch (err) {
    problem = `the spool cannot be read (${err.message})`;
  }
  let alerts = null;
  if (!problem && PROFILES[profile]?.counted !== false) {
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
  const counts = alerts === null ? `${files} spool files` : `${alerts} alerts, ${files} spool files`;
  const line = problem ? `unread: ${problem}` : `unsent past 15 minutes: ${counts}`;
  writeAtomically(status, JSON.stringify({ checked_at: Math.floor(now / 1000), exit, alerts, spool_files: files, line }), 0o644);
}

// Run as a program by the unit; imported by the tests.
if (process.argv[1] && fileURLToPath(import.meta.url) === fs.realpathSync(process.argv[1])) {
  const flags = {};
  const positional = [];
  const args = process.argv.slice(2);
  for (let i = 0; i < args.length; i += 1) {
    if (args[i] === "--profile" || args[i] === "--server") flags[args[i].slice(2)] = args[(i += 1)];
    else positional.push(args[i]);
  }
  const [spool, state, clientJs = "/opt/fourier/hub/client.js", socket = "/run/fourier-hub/guide.sock"] = positional;
  if (!spool || !state || !flags.server || !Object.hasOwn(PROFILES, flags.profile ?? "")) {
    console.error(`usage: send.mjs SPOOL_DIR STATE_FILE [HUB_CLIENT_JS] [SOCKET] --profile ${Object.keys(PROFILES).join("|")} --server NAME`);
    process.exit(2);
  }
  const { HubClient } = createRequire(import.meta.url)(clientJs);
  const hub = new HubClient({ socket });
  try {
    await sendSpool({ spool, state, hub, server: flags.server, profile: flags.profile });
  } finally {
    hub.close();
    writeStatus({ spool, status: path.join(path.dirname(state), "unsent.json"), profile: flags.profile });
  }
}
