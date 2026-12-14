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
import { sendSpool, writeStatus } from "../../script/creator-canary/send.mjs";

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

function spoolAlert(id, to = "@maple:41chan.net", body = `alert ${id}`) {
  fs.writeFileSync(path.join(spool, `${id}.json`), JSON.stringify({ id, to, body }));
}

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
  await sendSpool({ spool, state, hub });

  assert.deepEqual(hub.calls[0], ["createRoom", { invite: ["@maple:41chan.net"], is_direct: true, preset: "trusted_private_chat", name: "Alerts about your posts and gallery" }]);
  assert.deepEqual(hub.calls[1], ["say", "!dm1:41chan.net", "alert 7", "creator-canary-7"]);
  assert.deepEqual(receipt(7), { id: 7, event_id: "$event-2" });
  assert.equal(fs.existsSync(path.join(spool, "7.json")), false);
  assert.deepEqual(JSON.parse(fs.readFileSync(state, "utf8")), { "@maple:41chan.net": { room: "!dm1:41chan.net", joined: false } });
});

test("reuses the creator's DM while they are in it, or have not answered the invite yet", async () => {
  spoolAlert(1);
  const hub = fakeHub();
  await sendSpool({ spool, state, hub });

  hub.members["!dm1:41chan.net"] = 1; // invited, not joined yet
  spoolAlert(2);
  await sendSpool({ spool, state, hub });
  hub.members["!dm1:41chan.net"] = 2; // joined
  spoolAlert(3);
  await sendSpool({ spool, state, hub });

  assert.deepEqual(hub.calls.filter((c) => c[0] === "say").map((c) => c[1]), ["!dm1:41chan.net", "!dm1:41chan.net", "!dm1:41chan.net"]);
  assert.equal(hub.calls.filter((c) => c[0] === "createRoom").length, 1);
});

test("opens a new DM once the creator has left the old one", async () => {
  spoolAlert(1);
  const hub = fakeHub();
  await sendSpool({ spool, state, hub });
  hub.members["!dm1:41chan.net"] = 2;
  spoolAlert(2);
  await sendSpool({ spool, state, hub });

  hub.members["!dm1:41chan.net"] = 1; // they left
  spoolAlert(3);
  await sendSpool({ spool, state, hub });

  assert.equal(hub.calls.filter((c) => c[0] === "say").at(-1)[1], "!dm2:41chan.net");
});

test("keeps the text and says why when the send fails, and sends the rest", async () => {
  spoolAlert(4);
  spoolAlert(5, "@cedar:41chan.net");
  const hub = fakeHub({ failSay: "the homeserver answered 502" });
  await sendSpool({ spool, state, hub, log: () => {} });

  assert.deepEqual(receipt(4), { id: 4, error: "the homeserver answered 502" });
  assert.equal(fs.existsSync(path.join(spool, "4.json")), true, "the text stays until it is sent");
  assert.deepEqual(receipt(5), { id: 5, error: "the homeserver answered 502" });
});

test("leaves alone a file it did not get whole, and one that is not an alert", async () => {
  fs.writeFileSync(path.join(spool, ".8.json.tmp"), "{");
  fs.writeFileSync(path.join(spool, "9.json"), JSON.stringify({ id: 9, to: "not an mxid", body: "x" }));
  const logged = [];
  const hub = fakeHub();
  await sendSpool({ spool, state, hub, log: (line) => logged.push(line) });

  assert.deepEqual(hub.calls, []);
  assert.equal(fs.existsSync(path.join(spool, ".8.json.tmp")), true);
  assert.deepEqual(receipt(9), { id: 9, error: "9.json is not an alert the booru wrote: its to is not a Matrix ID" });
  assert.match(logged.join("\n"), /9\.json/);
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
  writeStatus({ spool, status: path.join(dir, "unsent.json"), now: NOW });

  assert.deepEqual(status(), { checked_at: NOW / 1000, exit: 0, alerts: 0, spool_files: 0, line: "unsent past 15 minutes: 0 alerts, 0 spool files", mode: 0o644 });
});

test("status: a late row or a late spool file is exit 1, naming both counts", () => {
  writeCount(2);
  spoolAlert(1);
  fs.utimesSync(path.join(spool, "1.json"), minutesAgo(16), minutesAgo(16));
  spoolAlert(2);
  writeStatus({ spool, status: path.join(dir, "unsent.json"), now: NOW });

  const got = status();
  assert.equal(got.exit, 1);
  assert.deepEqual([got.alerts, got.spool_files], [2, 1]);
  assert.equal(got.line, "unsent past 15 minutes: 2 alerts, 1 spool files");
});

test("status: no count from the booru, or an old one, is exit 2 saying which", () => {
  const file = path.join(dir, "unsent.json");
  writeStatus({ spool, status: file, now: NOW });
  assert.equal(status().exit, 2);
  assert.match(status().line, /no count from the booru/);

  writeCount(0, NOW - 6 * 60_000);
  writeStatus({ spool, status: file, now: NOW });
  assert.equal(status().exit, 2);
  assert.match(status().line, /the booru last counted 6 minutes ago/);
  assert.equal(status().alerts, null);
});

test("status: the room map stays readable by the sender alone", async () => {
  spoolAlert(1);
  await sendSpool({ spool, state, hub: fakeHub() });
  assert.equal(fs.statSync(state).mode & 0o777, 0o600);
});
