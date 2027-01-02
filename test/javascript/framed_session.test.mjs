// What the booru does when it is framed (inside Technetium) and a button has
// just dropped the gate's cookie: Matrix Log Out, Discard and Purge. The edge
// challenges a booru page asked for without that cookie, and its challenge
// page cannot be drawn in a frame, so reloading there left the panel on the
// browser's "refused to connect" page. Framed, the booru shows the signed-out
// state in place instead and asks its parent to sign it in again by the
// exchange it already uses. Also the Matrix token line: inside Technetium a
// token the gate cannot renew is replaced by Technetium before it lapses, so
// the line never tells that person to sign out. Run by `npm run test-js`.
import { test } from "node:test";
import assert from "node:assert/strict";

import {
  ASK, ANSWER, isFramed, signedOutMatrix, askParentToSignIn, matrixTokenLine, matrixTokenLife, signedOutLines,
  reloadIfItLoads, askOutcomeLine,
} from "../../app/interfaces/modulation/javascript/framed_session.js";

// A window whose parent records what it was sent and can answer.
function frameWindow() {
  const listeners = new Set();
  const timers = new Map();
  let nextTimer = 1;
  const parent = { sent: [], postMessage(data, origin) { this.sent.push({ data, origin }); } };
  const win = {
    parent,
    addEventListener(type, fn) { if (type === "message") { listeners.add(fn); } },
    removeEventListener(type, fn) { if (type === "message") { listeners.delete(fn); } },
    setTimeout(fn) { const id = nextTimer++; timers.set(id, fn); return id; },
    clearTimeout(id) { timers.delete(id); },
  };
  win.top = parent;
  win.self = win;
  return {
    win,
    parent,
    listening: () => listeners.size,
    deliver: (event) => [...listeners].forEach((fn) => fn(event)),
    expire: () => [...timers.values()].forEach((fn) => fn()),
  };
}

const ORIGINS = ["https://client.example", "https://build.client.example"];

test("a page is framed when its top window is not itself", () => {
  const w = {};
  w.self = w;
  w.top = w;
  assert.equal(isFramed(w), false);
  assert.equal(isFramed(frameWindow().win), true);
});

test("the signed-out Matrix observation reads nothing and keeps the monitor's GO", () => {
  const m = {
    expect: "cookie:fourier_session", observed: "cookie:fourier_session", linked: true, gate: "ok",
    digest: "abc", matrix_id: "someone", verified_at: 1, info: { token_expires_at: 2, renewable: false },
  };
  const out = signedOutMatrix(m);
  assert.deepEqual(out, {
    expect: "cookie:fourier_session", observed: null, linked: false, gate: null,
    digest: null, matrix_id: null, verified_at: null, info: null,
  });
  assert.equal(m.linked, true, "the observation it was given is not changed");
});

test("asking to sign in again posts once to each frame origin, never to any origin", () => {
  const f = frameWindow();
  askParentToSignIn(f.win, ORIGINS);
  assert.deepEqual(f.parent.sent, ORIGINS.map((origin) => ({ data: { type: ASK }, origin })));
  assert.ok(f.parent.sent.every((s) => s.origin !== "*"));
});

test("the parent's answer settles the ask and stops listening", async () => {
  const f = frameWindow();
  const asked = askParentToSignIn(f.win, ORIGINS);
  f.deliver({ source: f.parent, origin: ORIGINS[0], data: { type: ANSWER, ok: true } });
  assert.deepEqual(await asked, { answered: true, ok: true, reason: null });
  assert.equal(f.listening(), 0);
});

test("a refusal carries the parent's reason", async () => {
  const f = frameWindow();
  const asked = askParentToSignIn(f.win, ORIGINS);
  f.deliver({ source: f.parent, origin: ORIGINS[1], data: { type: ANSWER, ok: false, reason: "signed out of Matrix" } });
  assert.deepEqual(await asked, { answered: true, ok: false, reason: "signed out of Matrix" });
});

test("an answer from another origin, another window or of another type is ignored", async () => {
  const f = frameWindow();
  const asked = askParentToSignIn(f.win, ORIGINS);
  f.deliver({ source: f.parent, origin: "https://elsewhere.example", data: { type: ANSWER, ok: true } });
  f.deliver({ source: {}, origin: ORIGINS[0], data: { type: ANSWER, ok: true } });
  f.deliver({ source: f.parent, origin: ORIGINS[0], data: { type: "something-else", ok: true } });
  f.deliver({ source: f.parent, origin: ORIGINS[0], data: "chanbooru:signed-in" });
  assert.equal(f.listening(), 1, "still waiting for a real answer");
  f.expire();
  assert.deepEqual(await asked, { answered: false, ok: false, reason: null });
  assert.equal(f.listening(), 0);
});

test("only a literal true is a yes", async () => {
  const f = frameWindow();
  const asked = askParentToSignIn(f.win, ORIGINS);
  f.deliver({ source: f.parent, origin: ORIGINS[0], data: { type: ANSWER, ok: "yes" } });
  assert.equal((await asked).ok, false);
});

// The token lines. `left`, `ago` and `renewsIn` are the already-drawn
// counters; the words around them are what is tested.
const T = { left: "[left]", ago: "[ago]", renewsIn: "[renews]" };

test("a renewable token says the gate renews it, framed or not", () => {
  for (const framed of [true, false]) {
    assert.match(matrixTokenLine({ ...T, renewable: true, lapsed: false, framed }), /gate renews it \[renews\] from now/);
    assert.match(matrixTokenLine({ ...T, renewable: true, lapsed: true, framed }), /renews it on your next request/);
  }
});

test("framed, a token the gate cannot renew never tells the person to sign out", () => {
  for (const lapsed of [false, true]) {
    const line = matrixTokenLine({ ...T, renewable: false, lapsed, framed: true });
    assert.doesNotMatch(line, /sign (out|in)/i);
    assert.match(line, /Technetium/);
  }
  assert.doesNotMatch(matrixTokenLife({ renewable: false, framed: true }), /sign (out|in)/i);
  assert.match(matrixTokenLife({ renewable: false, framed: true }), /Technetium/);
});

test("framed, the line says Technetium replaces the token before it lapses, while it is open", () => {
  const line = matrixTokenLine({ ...T, renewable: false, lapsed: false, framed: true });
  assert.match(line, /\[left\] left/);
  assert.match(line, /before it lapses/);
  assert.match(line, /while Technetium is open/);
  assert.doesNotMatch(line, /CANNOT/);
});

test("framed and lapsed, the line says when the count is of an older token", () => {
  const line = matrixTokenLine({ ...T, renewable: false, lapsed: true, framed: true });
  assert.match(line, /\[ago\] ago/);
  assert.match(line, /last read/);
  assert.doesNotMatch(line, /EXPIRED/);
});

test("in a plain tab, a token the gate cannot renew names Technetium and the way out here", () => {
  const live = matrixTokenLine({ ...T, renewable: false, lapsed: false, framed: false });
  assert.match(live, /Technetium/);
  assert.match(live, /sign out of Matrix here and in again/);
  const lapsed = matrixTokenLine({ ...T, renewable: false, lapsed: true, framed: false });
  assert.match(lapsed, /\[ago\] ago/);
  assert.match(lapsed, /pictures from Matrix are refused/);
  assert.match(matrixTokenLife({ renewable: false, framed: false }), /sign out and in here/);
});

test("the token card's renewable line is unchanged", () => {
  for (const framed of [true, false]) {
    assert.equal(matrixTokenLife({ renewable: true, framed }), "; the gate renews it on use.");
  }
});

test("the signed-out lines say what happened, what comes back by itself, and how to stay out", () => {
  for (const after of ["logout", "purge"]) {
    const text = signedOutLines(after).join(" ");
    assert.match(text, /Technetium is still signed in to Matrix/);
    assert.match(text, /signs the booru in again/);
    assert.match(text, /will not open in this panel/);
    assert.match(text, /To stay signed out, sign out of Technetium/);
  }
  assert.match(signedOutLines("logout")[0], /signed out of Matrix on the booru/);
  assert.match(signedOutLines("purge")[0], /Purged/);
});

// A window whose fetch answers with the given status (or throws) and whose
// reload is counted.
function loadingWindow(answer) {
  const win = { fetched: [], reloads: 0, location: { reload() { win.reloads += 1; } } };
  win.fetch = (url, opts) => {
    win.fetched.push({ url, opts });
    return answer === "throw" ? Promise.reject(new TypeError("network")) : Promise.resolve({ ok: answer < 400, status: answer });
  };
  return win;
}

test("the page reloads only when a booru page came back, never into a challenge", async () => {
  const ok = loadingWindow(200);
  assert.equal(await reloadIfItLoads(ok), true);
  assert.equal(ok.reloads, 1);
  assert.equal(ok.fetched[0].url, "/modulation/session_status");
  assert.equal(ok.fetched[0].opts.credentials, "same-origin");

  for (const answer of [403, 503, "throw"]) {
    const w = loadingWindow(answer);
    assert.equal(await reloadIfItLoads(w), false, String(answer));
    assert.equal(w.reloads, 0, String(answer));
  }
});

test("each outcome of the ask says what happens next, and none sends the person elsewhere", () => {
  assert.match(askOutcomeLine({ answered: false, ok: false, reason: null }), /did not answer/);
  assert.match(askOutcomeLine({ answered: false, ok: false, reason: null }), /next renews its token/);
  assert.match(askOutcomeLine({ answered: true, ok: false, reason: "no token" }), /no token/);
  assert.match(askOutcomeLine({ answered: true, ok: true, reason: null }, false), /still has no session/);
  for (const line of [
    askOutcomeLine({ answered: false, ok: false, reason: null }),
    askOutcomeLine({ answered: true, ok: false, reason: "x" }),
    askOutcomeLine({ answered: true, ok: true, reason: null }, false),
  ]) {
    assert.doesNotMatch(line, /sign (out|in) (of|to) Matrix/i);
    assert.match(line, /Check again/);
  }
});
