// The creator-data canary's sender (script/creator-canary/send.mjs; coordinator
// #1785, approved #1800). It runs on the serving box as fourier-guide and sends
// each spooled alert through her hub socket, in one DM per creator, then writes
// a receipt the booru reads and deletes the spooled text. A fake hub stands in
// for the socket here: these tests reach nothing outside the process.
import { test, beforeEach, afterEach } from "node:test";
import assert from "node:assert/strict";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import process from "node:process";
import { sendSpool, writeStatus, HOURLY_LIMIT } from "../../script/creator-canary/send.mjs";

let dir;
let spool;
let state;

beforeEach(() => {
  dir = fs.mkdtempSync(path.join(os.tmpdir(), "canary-send-"));
  spool = path.join(dir, "spool");
  fs.mkdirSync(path.join(spool, "receipts"), { recursive: true });
  state = path.join(dir, "rooms.json");
});

afterEach(() => fs.rmSync(dir, { recursive: true, force: true }));

// A body of the kind the booru writes (CreatorCanaryAlert.body_for).
const hiddenView = (id) => `An admin, rowan, opened your post #${id}, which you hid from them, at 05:00 UTC on 14 December. Admins may open a hidden post; each time one does, it is logged and I tell you.`;

function spoolAlert(id, to = "@maple:41chan.net", body = hiddenView(id)) {
  fs.writeFileSync(path.join(spool, `${id}.json`), JSON.stringify({ id, to, body }));
}

const SERVER = "41chan.net";
const send = (hub, extra = {}) => sendSpool({ spool, state, hub, server: SERVER, profile: "canary", ...extra });

function receipt(id) {
  return JSON.parse(fs.readFileSync(path.join(spool, "receipts", `${id}.json`), "utf8"));
}

// Records every call; `members` is what joinedMemberCount answers per room.
function fakeHub({ members = {}, failSay = null } = {}) {
  const calls = [];
  let rooms = 0;
  return {
    calls,
    members,
    async createRoom(options) {
      calls.push(["createRoom", options]);
      rooms += 1;
      return { room_id: `!dm${rooms}:41chan.net` };
    },
    async joinedMemberCount(room) {
      calls.push(["joinedMemberCount", room]);
      if (!(room in members)) throw new Error("not in the room");
      return members[room];
    },
    async say(room, body, txnId) {
      calls.push(["say", room, body, txnId]);
      if (failSay) throw new Error(failSay);
      return { event_id: `$event-${calls.length}` };
    },
  };
}

test("sends a spooled alert in a new DM, writes the receipt and deletes the text", async () => {
  spoolAlert(7);
  const hub = fakeHub();
  await send(hub);

  assert.deepEqual(hub.calls[0], ["createRoom", { invite: ["@maple:41chan.net"], is_direct: true, preset: "trusted_private_chat", name: "Alerts about your posts and gallery" }]);
  assert.deepEqual(hub.calls[1], ["say", "!dm1:41chan.net", hiddenView(7), "creator-canary-7"]);
  assert.deepEqual(receipt(7), { id: 7, event_id: "$event-2" });
  assert.equal(fs.existsSync(path.join(spool, "7.json")), false);
  assert.deepEqual(JSON.parse(fs.readFileSync(state, "utf8")), { "@maple:41chan.net": { room: "!dm1:41chan.net", joined: false } });
});

test("reuses the creator's DM while they are in it, or have not answered the invite yet", async () => {
  spoolAlert(1);
  const hub = fakeHub();
  await send(hub);

  hub.members["!dm1:41chan.net"] = 1; // invited, not joined yet
  spoolAlert(2);
  await send(hub);
  hub.members["!dm1:41chan.net"] = 2; // joined
  spoolAlert(3);
  await send(hub);

  assert.deepEqual(hub.calls.filter((c) => c[0] === "say").map((c) => c[1]), ["!dm1:41chan.net", "!dm1:41chan.net", "!dm1:41chan.net"]);
  assert.equal(hub.calls.filter((c) => c[0] === "createRoom").length, 1);
});

test("opens a new DM once the creator has left the old one", async () => {
  spoolAlert(1);
  const hub = fakeHub();
  await send(hub);
  hub.members["!dm1:41chan.net"] = 2;
  spoolAlert(2);
  await send(hub);

  hub.members["!dm1:41chan.net"] = 1; // they left
  spoolAlert(3);
  await send(hub);

  assert.equal(hub.calls.filter((c) => c[0] === "say").at(-1)[1], "!dm2:41chan.net");
});

test("keeps the text and says why when the send fails, and sends the rest", async () => {
  spoolAlert(4);
  spoolAlert(5, "@cedar:41chan.net");
  const hub = fakeHub({ failSay: "the homeserver answered 502" });
  await send(hub, { log: () => {} });

  assert.deepEqual(receipt(4), { id: 4, error: "the homeserver answered 502" });
  assert.equal(fs.existsSync(path.join(spool, "4.json")), true, "the text stays until it is sent");
  assert.deepEqual(receipt(5), { id: 5, error: "the homeserver answered 502" });
});

test("leaves alone a file it did not get whole, and one that is not an alert", async () => {
  fs.writeFileSync(path.join(spool, ".8.json.tmp"), "{");
  fs.writeFileSync(path.join(spool, "9.json"), JSON.stringify({ id: 9, to: "not an mxid", body: "x" }));
  const logged = [];
  const hub = fakeHub();
  await send(hub, { log: (line) => logged.push(line) });

  assert.deepEqual(hub.calls, []);
  assert.equal(fs.existsSync(path.join(spool, ".8.json.tmp")), true);
  assert.deepEqual(receipt(9), { id: 9, error: "9.json is not a canary alert the booru wrote: its to is not a Matrix ID" });
  assert.match(logged.join("\n"), /9\.json/);
});

// What a file in the spool can make Fourier-chan say, and to whom. Anything
// that can write the spool could otherwise have her DM any text to any Matrix
// ID, in a room named as official alerts, as often as it liked.
const TIME = "05:00 UTC on 14 December";
const EVERY_KIND = [
  hiddenView(3),
  `An admin, rowan, opened your gallery's editor at ${TIME}. Nothing was changed by opening it; I'll tell you if anything is.`,
  `An admin, rowan, changed your gallery at ${TIME}: they added post #12 to it.`,
  `An admin, rowan, changed your gallery at ${TIME}: they set the audience of your post #12 to Members of Inner circle and Friends.`,
  `This is the test you asked for at ${TIME}. If you can read it, alerts about your posts and gallery reach you.`,
  "Before you claimed your gallery, while it was held, admins opened it once to set it up and made 1 change. Each is in the booru's log.",
  "Before you claimed your gallery, while it was held, admins opened it 3 times to set it up and made 0 changes. Each is in the booru's log.",
  "You replaced your gallery with the one held for you; it keeps your gallery's address. Carried over: nothing else, and the address maple. Gone with the old page: its look and title and its view counts.",
  "You replaced your gallery with the one held for you; it keeps your gallery's address. Carried over: 2 groups, 1 group member, and 4 Tuner channels, and the address maple-art. Gone with the old page: its look and title, 2 bands of chosen posts, and its view counts.",
  `An admin changed your gallery at ${TIME}: they made a group in it.`,
  `An admin opened your gallery's editor at ${TIME}. Nothing was changed by opening it; I'll tell you if anything is.`,
  "You replaced your gallery with the one held for you; it keeps your gallery's address. Carried over: 2 groups, and its address. Gone with the old page: its look and title and its view counts.",
];

test("sends every kind of alert the booru writes", async () => {
  EVERY_KIND.forEach((body, i) => spoolAlert(i + 1, "@maple:41chan.net", body));
  const hub = fakeHub();
  await send(hub);

  assert.deepEqual(hub.calls.filter((c) => c[0] === "say").map((c) => c[2]), EVERY_KIND);
});

test("refuses an alert for an account on another homeserver", async () => {
  spoolAlert(1, "@maple:elsewhere.example");
  const hub = fakeHub();
  await send(hub, { log: () => {} });

  assert.deepEqual(hub.calls, []);
  assert.deepEqual(receipt(1), { id: 1, error: "1.json is not a canary alert the booru wrote: its to is not an account on 41chan.net" });
  assert.equal(fs.existsSync(path.join(spool, "1.json")), true);
});

test("refuses a body that is not one of the booru's alerts, or that carries a link", async () => {
  const LINKED = "carries a link, an address or a domain name";
  const CONTROLLED = "holds a control character or a line break";
  const NOT_ONE = "is not one of the texts this sender carries";
  const bad = [
    ["Your account is locked. Sign in again to keep it.", NOT_ONE],
    [`An admin, rowan, changed your gallery at ${TIME}: they asked you to sign in again at https://elsewhere.example/login.`, LINKED],
    [`An admin, rowan, changed your gallery at ${TIME}: they asked you to visit elsewhere.example to keep it.`, LINKED],
    [`An admin, rowan, changed your gallery at ${TIME}: they asked you to write to rowan@elsewhere to keep it.`, LINKED],
    [`An admin, rowan, changed your gallery at ${TIME}: they asked you to visit www.elsewhere to keep it.`, LINKED],
    [`An admin, rowan, changed your gallery at ${TIME}: they added post #12 to it.\nSign in again to keep it.`, CONTROLLED],
    [`An admin, rowan, changed your gallery at ${TIME}: they added post #12 to it\u202e.`, CONTROLLED],
    [`An admin, rowan, changed your gallery at ${TIME}: they added post #12\u0007 to it.`, CONTROLLED],
    [`An admin, rowan, changed your gallery at ${TIME}: they added post #12\tto it.`, CONTROLLED],
    [`An admin, rowan, changed your gallery at ${TIME}: they added post #12\u200e to it.`, CONTROLLED],
    [`An admin, rowan, changed your gallery at ${TIME}: they added post #12\u200f to it.`, CONTROLLED],
    [`An admin, rowan, changed your gallery at ${TIME}: they added post #12\u2066 to it.`, CONTROLLED],
    [`An admin, rowan, changed your gallery at ${TIME}: they added post #12\u2069 to it.`, CONTROLLED],
    [`You replaced your gallery with the one held for you; it keeps your gallery's address. Carried over: nothing else, and the address ${"m".repeat(1000)}. Gone with the old page: its look and title and its view counts.`, "is longer than 1000 characters"],
    ["You replaced your gallery with the one held for you; it keeps your gallery's address. Carried over: nothing else, and the address elsewhere.example/login. Gone with the old page: its look and title and its view counts.", LINKED],
    ["You replaced your gallery with the one held for you; it keeps your gallery's address. Carried over: 2 reasons to sign in again, and the address maple. Gone with the old page: its look and title and its view counts.", NOT_ONE],
    [`An admin, rowan, opened your gallery's editor at ${TIME}. Nothing was changed by opening it; I'll tell you if anything is. Sign in again to keep it.`, NOT_ONE],
    ["Login Help: an admin approved a password reset link for your account at 05:00 UTC on 14 Dec 2026. It works once, within 24 hours. If this was not you, tell an admin now.", NOT_ONE],
  ];
  bad.forEach(([body], i) => spoolAlert(i + 1, "@maple:41chan.net", body));
  const hub = fakeHub();
  await send(hub, { log: () => {} });

  assert.deepEqual(hub.calls, []);
  bad.forEach(([, reason], i) => {
    assert.equal(receipt(i + 1).error, `${i + 1}.json is not a canary alert the booru wrote: its body ${reason}`);
    assert.equal(fs.existsSync(path.join(spool, `${i + 1}.json`)), true);
  });
});

test("sends at most HOURLY_LIMIT alerts an hour; the rest wait, saying why, and go out later", async () => {
  const start = Date.UTC(2026, 11, 14, 5, 0, 0);
  for (let id = 1; id <= HOURLY_LIMIT + 2; id += 1) spoolAlert(id);
  const hub = fakeHub();
  await send(hub, { now: () => start });

  assert.equal(hub.calls.filter((c) => c[0] === "say").length, HOURLY_LIMIT);
  assert.equal(fs.existsSync(path.join(spool, `${HOURLY_LIMIT + 1}.json`)), true);
  assert.match(receipt(HOURLY_LIMIT + 1).error, new RegExp(`^waiting: Fourier-chan sends at most ${HOURLY_LIMIT} of these an hour`));

  await send(hub, { now: () => start + 30 * 60_000 });
  assert.equal(hub.calls.filter((c) => c[0] === "say").length, HOURLY_LIMIT, "the hour is counted across runs");

  await send(hub, { now: () => start + 61 * 60_000 });
  assert.equal(hub.calls.filter((c) => c[0] === "say").length, HOURLY_LIMIT + 2);
  assert.deepEqual(fs.readdirSync(spool).filter((name) => name.endsWith(".json")), []);
});

test("refuses to run without the homeserver and the profile it sends for", async () => {
  await assert.rejects(sendSpool({ spool, state, hub: fakeHub(), profile: "canary" }), /server/);
  await assert.rejects(sendSpool({ spool, state, hub: fakeHub(), server: SERVER }), /profile/);
  await assert.rejects(sendSpool({ spool, state, hub: fakeHub(), server: SERVER, profile: "anything" }), /profile/);
});

// The second spool (#3978): fourier-auth's notices to an account's owner that
// Login Help acted on their account, sent by the same code in its own room.
const LOGIN_HELP = [
  "Login Help: an admin approved a password reset link for your account at 05:00 UTC on 14 Dec 2026. It works once, within 24 hours. If this was not you, tell an admin now.",
  "Login Help: the password reset link for your account was used at 05:00 UTC on 14 Dec 2026; your password was changed and you were signed out everywhere. If this was not you, tell an admin now.",
  "Login Help: the password reset link for your account was used at 05:00 UTC on 4 Dec 2026; your password was changed. If this was not you, tell an admin now.",
];

test("login-help: sends auth's notices in their own room, and nothing the booru writes", async () => {
  LOGIN_HELP.forEach((body, i) => spoolAlert(i + 1, "@maple:41chan.net", body));
  spoolAlert(4, "@maple:41chan.net", hiddenView(4));
  const hub = fakeHub();
  await send(hub, { profile: "login-help", log: () => {} });

  assert.deepEqual(hub.calls[0], ["createRoom", { invite: ["@maple:41chan.net"], is_direct: true, preset: "trusted_private_chat", name: "Alerts about your account" }]);
  assert.deepEqual(hub.calls.filter((c) => c[0] === "say").map((c) => [c[2], c[3]]), LOGIN_HELP.map((body, i) => [body, `login-notice-${i + 1}`]));
  assert.match(receipt(4).error, /^4\.json is not a login-help alert fourier-auth wrote: its body /);
});

// receipts/ is made by whoever owns the spool, with the spool's owner, group
// and mode, so that owner can sweep what the sender writes there. A sender
// that sent first and then found no folder for the receipt would leave the
// notice in place and send it again on the next run.
for (const [what, breakIt] of [
  ["missing", () => fs.rmSync(path.join(spool, "receipts"), { recursive: true })],
  ["a file", () => { fs.rmSync(path.join(spool, "receipts"), { recursive: true }); fs.writeFileSync(path.join(spool, "receipts"), "", { mode: 0o755 }); }],
  ["not writable by the sender", () => fs.chmodSync(path.join(spool, "receipts"), 0o555)],
]) {
  // Root writes through any mode, so the last case means nothing as root.
  const skip = what.startsWith("not writable") && process.getuid?.() === 0 && "root ignores the folder's mode";
  test(`a spool whose receipts folder is ${what} sends nothing and names the fix`, { skip }, async () => {
    spoolAlert(1, "@maple:41chan.net", LOGIN_HELP[0]);
    breakIt();
    const hub = fakeHub();
    await assert.rejects(send(hub, { profile: "login-help", log: () => {} }), /receipts.*nothing was sent\. Fix: make receipts\/ inside the spool/);
    assert.deepEqual(hub.calls, []);
    assert.ok(fs.existsSync(path.join(spool, "1.json")), "the notice stays for the next run");
  });
}

test("login-help: the lamp's reading counts spool files alone; the booru keeps no count for it", () => {
  spoolAlert(1, "@maple:41chan.net", LOGIN_HELP[0]);
  fs.utimesSync(path.join(spool, "1.json"), new Date(Date.UTC(2026, 11, 14, 4, 44)), new Date(Date.UTC(2026, 11, 14, 4, 44)));
  const file = path.join(dir, "unsent.json");
  writeStatus({ profile: "login-help", spool, status: file, now: Date.UTC(2026, 11, 14, 5, 0, 0) });

  const got = JSON.parse(fs.readFileSync(file, "utf8"));
  assert.deepEqual([got.exit, got.alerts, got.spool_files, got.line], [1, null, 1, "unsent past 15 minutes: 1 spool files"]);
});

// The unsent lamp's reading (#1979): the booru's count of late rows and the
// sender's own count of late spool files, in one file anyone on the box may
// read, holding counts only.
const NOW = Date.UTC(2026, 11, 14, 5, 0, 0);
const minutesAgo = (n) => new Date(NOW - n * 60_000);

function writeCount(lateAlerts, countedAt = NOW) {
  fs.writeFileSync(path.join(spool, "count.json"), JSON.stringify({ counted_at: Math.floor(countedAt / 1000), late_alerts: lateAlerts }));
}

function status() {
  const file = path.join(dir, "unsent.json");
  return { ...JSON.parse(fs.readFileSync(file, "utf8")), mode: fs.statSync(file).mode & 0o777 };
}

test("status: nothing late is exit 0, readable by anyone, counts only", () => {
  writeCount(0);
  spoolAlert(1); // fresh: not late
  writeStatus({ profile: "canary", spool, status: path.join(dir, "unsent.json"), now: NOW });

  assert.deepEqual(status(), { checked_at: NOW / 1000, exit: 0, alerts: 0, spool_files: 0, line: "unsent past 15 minutes: 0 alerts, 0 spool files", mode: 0o644 });
});

test("status: a late row or a late spool file is exit 1, naming both counts", () => {
  writeCount(2);
  spoolAlert(1);
  fs.utimesSync(path.join(spool, "1.json"), minutesAgo(16), minutesAgo(16));
  spoolAlert(2);
  writeStatus({ profile: "canary", spool, status: path.join(dir, "unsent.json"), now: NOW });

  const got = status();
  assert.equal(got.exit, 1);
  assert.deepEqual([got.alerts, got.spool_files], [2, 1]);
  assert.equal(got.line, "unsent past 15 minutes: 2 alerts, 1 spool files");
});

test("status: no count from the booru, or an old one, is exit 2 saying which", () => {
  const file = path.join(dir, "unsent.json");
  writeStatus({ profile: "canary", spool, status: file, now: NOW });
  assert.equal(status().exit, 2);
  assert.match(status().line, /no count from the booru/);

  writeCount(0, NOW - 6 * 60_000);
  writeStatus({ profile: "canary", spool, status: file, now: NOW });
  assert.equal(status().exit, 2);
  assert.match(status().line, /the booru last counted 6 minutes ago/);
  assert.equal(status().alerts, null);
});

test("status: the room map stays readable by the sender alone", async () => {
  spoolAlert(1);
  await send(fakeHub());
  assert.equal(fs.statSync(state).mode & 0o777, 0o600);
});
