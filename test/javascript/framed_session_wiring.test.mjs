// The wiring of framed_session.js into the two scripts that use it: the
// Manage Session bar (modulation_session_bar.js) and Hard refresh / Purge
// (modulation_site_reset.js). framed_session.test.mjs proves the pieces; this
// proves the scripts call them, because a broken call site passed every test
// there (board #4944: six broken versions of these two scripts, all green).
// In a frame, a reload without the gate's cookie leaves Technetium's panel on
// the browser's "refused to connect" page (board #4877), so each path below
// says whether it reloads, framed and not.
//
// Also the hold: signed out in a frame, a click on a booru link or a form
// submit is held and the panel opens on Sign in again, because loading that
// page would hit the same refusal.
//
// Both scripts import extensionless siblings and call jQuery's ready at load,
// so this loads the REAL scripts, as blacklists_adopt.test.mjs does, with
// Notice stubbed to record, against a fake page of the few elements they
// touch. The scripts themselves are not copied or edited. Run by
// `npm run test-js`.
import { test, beforeEach } from "node:test";
import assert from "node:assert/strict";
import { registerHooks } from "node:module";
import { setImmediate as settle } from "node:timers/promises";

const NOTICE = "export default { error(m) { globalThis.notices.push(['error', m]); }, info(m) { globalThis.notices.push(['info', m]); } };";
registerHooks({
  resolve(specifier, context, next) {
    if (specifier === "../../../javascript/src/javascripts/notice") {
      return { url: "data:text/javascript," + encodeURIComponent(NOTICE), shortCircuit: true };
    }
    if (specifier === "./framed_session") { return next("./framed_session.js", context); }
    return next(specifier, context);
  },
});

const ORIGIN = "https://booru.test";
const PARENT = "https://chat.test";

// An element: what the scripts read and write, no more. querySelector hands
// back one child per selector, made on first ask, except [data-act="..."],
// which is found only while some child's markup carries that button.
class El {
  constructor(attrs = {}) {
    this.attrs = { ...attrs };
    this.dataset = {};
    this.classes = new Set();
    this.classList = {
      add: (...c) => c.forEach((x) => this.classes.add(x)),
      remove: (...c) => c.forEach((x) => this.classes.delete(x)),
      contains: (c) => this.classes.has(c),
      toggle: (c, on) => { if (on ?? !this.classes.has(c)) { this.classes.add(c); } else { this.classes.delete(c); } return this.classes.has(c); },
    };
    this.innerHTML = "";
    this.textContent = "";
    this.hidden = false;
    this.listeners = [];
    this.children = new Map();
    this.focused = 0;
    this.parentEl = null;
  }
  getAttribute(k) { return this.attrs[k] ?? null; }
  setAttribute(k, v) { this.attrs[k] = String(v); }
  hasAttribute(k) { return k in this.attrs; }
  removeAttribute(k) { delete this.attrs[k]; }
  addEventListener(type, fn) { this.listeners.push({ type, fn }); }
  removeEventListener(type, fn) { this.listeners = this.listeners.filter((l) => l.type !== type || l.fn !== fn); }
  fire(type, event) { this.listeners.filter((l) => l.type === type).forEach((l) => l.fn(event)); }
  focus() { this.focused += 1; }
  contains(el) { for (let e = el; e; e = e.parentEl) { if (e === this) { return true; } } return false; }
  closest(sel) { return this.closestMap?.[sel] ?? null; }
  querySelectorAll() { return []; }
  markup() { return [this.innerHTML, ...[...this.children.values()].map((c) => c.markup())].join(""); }
  querySelector(sel) {
    const act = sel.match(/^\[data-act="([^"]+)"\]$/);
    if (act && !this.markup().includes(`data-act="${act[1]}"`)) { return null; }
    if (!this.children.has(sel)) { const c = new El(); c.parentEl = this; this.children.set(sel, c); }
    return this.children.get(sel);
  }
}

// A button inside an element, as an event target.
const buttonIn = (host, act) => ({ parentEl: host, closest: (sel) => (sel === "[data-act]" ? { dataset: { act } } : null), dataset: { act } });

// A link, as a click target.
function link(href, attrs = {}) {
  const a = new El({ href, ...attrs });
  a.closestMap = { "a[href]": a };
  return a;
}

// A click or submit as the browser hands it to the page.
function navEvent(type, target, extra = {}) {
  return {
    type, target, button: 0, metaKey: false, ctrlKey: false, shiftKey: false, altKey: false, ...extra,
    defaultPrevented: false, stopped: false,
    preventDefault() { this.defaultPrevented = true; },
    stopPropagation() { this.stopped = true; },
  };
}

let page;
let routes;

// A fresh page each test: the bar, its pill, the reset box, a window that is
// framed or not, and fetch answered from `routes` ("METHOD /path" -> status).
function makePage({ framed }) {
  const doc = {
    listeners: [],
    hidden: false,
    cookie: "",
    byId: {},
    byQuery: {},
    getElementById(id) { return this.byId[id] ?? null; },
    querySelector(sel) { return this.byQuery[sel] ?? null; },
    addEventListener(type, fn, capture = false) { this.listeners.push({ type, fn, capture: capture === true || capture?.capture === true }); },
    removeEventListener() {},
    dispatchEvent(event) { this.listeners.filter((l) => l.type === event.type).forEach((l) => l.fn(event)); return true; },
    // Capture listeners, then (unless one stopped it) the bubbling ones.
    navigate(event) {
      for (const phase of [true, false]) {
        for (const l of this.listeners.filter((x) => x.type === event.type && x.capture === phase)) {
          if (event.stopped) { return event; }
          l.fn(event);
        }
      }
      return event;
    },
  };

  const group = new El();
  group.classes.add("modnav");
  const bar = new El();
  bar.closestMap = { ".modnav": group };
  bar.dataset.observation = JSON.stringify({
    now: 1000,
    booru: { expect: "cookie:b", observed: "cookie:b", signed_in: true, name: "someone" },
    matrix: { expect: "cookie:m", observed: "cookie:m", linked: true, matrix_id: "someone", digest: "d1" },
  });
  bar.dataset.frameOrigins = JSON.stringify([PARENT]);
  const toggle = new El();
  doc.byId["modnav-session"] = bar;
  doc.byId["modnav-session-toggle"] = toggle;
  doc.byQuery['meta[name="csrf-token"]'] = { content: "t" };

  const box = new El();
  box.dataset.frameOrigins = JSON.stringify([PARENT]);
  const confirmBox = box.querySelector(".modnav-reset-confirm");
  confirmBox.hidden = true;
  confirmBox.innerHTML = '<button data-act="purge-cancel">Cancel</button><button data-act="purge-go">Purge</button>';
  box.querySelector('[data-act="purge"]');
  doc.byQuery[".modnav-reset"] = box;

  const parent = { sent: [], postMessage(data, origin) { this.sent.push({ data, origin }); } };
  const win = {
    parent,
    listeners: [],
    timers: [],
    addEventListener(type, fn) { this.listeners.push({ type, fn }); },
    removeEventListener(type, fn) { this.listeners = this.listeners.filter((l) => l.type !== type || l.fn !== fn); },
    setTimeout(fn, ms) { this.timers.push({ fn, ms }); return this.timers.length; },
    clearTimeout() {},
    fire(type, event = { type }) { this.listeners.filter((l) => l.type === type).forEach((l) => l.fn(event)); },
    fetch: (...a) => globalThis.fetch(...a),
    get location() { return globalThis.location; },
  };
  win.self = win;
  win.top = framed ? parent : win;

  const loc = { href: `${ORIGIN}/posts?tags=a`, origin: ORIGIN, reloads: 0, reload() { this.reloads += 1; } };

  routes = {};
  const fetched = [];
  globalThis.fetch = (url, opts = {}) => {
    const key = `${opts.method || "GET"} ${String(url).replace(ORIGIN, "")}`;
    fetched.push(key);
    const status = routes[key] ?? 200;
    if (status === null) { return Promise.reject(new TypeError("network")); }
    return Promise.resolve({ ok: status >= 200 && status < 300, status, json: () => Promise.resolve({ now: 1001, booru: {}, matrix: {} }) });
  };
  globalThis.document = doc;
  globalThis.window = win;
  globalThis.location = loc;
  globalThis.localStorage = { getItem: () => null, setItem() {}, removeItem() {}, clear() {} };
  globalThis.sessionStorage = { clear() {} };
  globalThis.notices = [];
  page = { doc, bar, group, toggle, box, confirmBox, win, loc, fetched, parent };
  return page;
}

// Let every pending promise run, however many steps deep.
async function flush() { for (let i = 0; i < 30; i += 1) { await settle(); } }

const matrixStatus = () => page.bar.querySelector('[data-monitor="matrix"] [data-region="status"]').textContent;
const matrixControls = () => page.bar.querySelector('[data-monitor="matrix"] [data-region="controls"]').innerHTML;
const errors = () => globalThis.notices.filter(([k]) => k === "error");

// The scripts, loaded once each. Purge and Hard refresh read "framed" when the
// module loads, so that one loads twice: once in a frame, once in a tab.
globalThis.$ = () => ({ ready() {} });
globalThis.setInterval = () => 0;
makePage({ framed: false });
const { default: Bar } = await import("../../app/interfaces/modulation/javascript/modulation_session_bar.js");
const { default: ResetInTab } = await import("../../app/interfaces/modulation/javascript/modulation_site_reset.js?tab");
makePage({ framed: true });
const { default: ResetInFrame } = await import("../../app/interfaces/modulation/javascript/modulation_site_reset.js?frame");

beforeEach(() => { globalThis.notices = []; });

async function logOut() {
  page.bar.fire("click", { target: buttonIn(page.bar, "matrix-logout") });
  await flush();
}

async function purge() {
  page.box.fire("click", { target: buttonIn(page.box, "purge") });
  const go = { ...buttonIn(page.box, "purge-go"), disabled: false, textContent: "" };
  page.box.fire("click", { target: go });
  await flush();
}

// --- Matrix Log Out, the bar ------------------------------------------------

test("in a frame, Log Out does not reload: the bar says signed out here and offers Sign in again", async () => {
  makePage({ framed: true });
  Bar.boot();
  await logOut();
  assert.deepEqual(page.fetched.slice(0, 2), ["POST /fourier/logout", "POST /modulation/matrix_logout"]);
  assert.equal(page.loc.reloads, 0);
  assert.equal(matrixStatus(), "signed out here");
  assert.match(matrixControls(), /data-act="matrix-again"/);
  assert.deepEqual(errors(), []);
});

test("in a tab, Log Out reloads, as every sign-in change does", async () => {
  makePage({ framed: false });
  Bar.boot();
  await logOut();
  assert.equal(page.loc.reloads, 1);
});

test("in a frame, a sign-out the booru refused is said, and not shown as done", async () => {
  makePage({ framed: true });
  Bar.boot();
  routes["POST /modulation/matrix_logout"] = 500;
  await logOut();
  assert.equal(page.loc.reloads, 0);
  assert.notEqual(matrixStatus(), "signed out here");
  assert.doesNotMatch(matrixControls(), /matrix-again/);
  assert.equal(errors().length, 1);
  assert.match(errors()[0][1], /did not finish \(HTTP 500\)/);
});

test("signed out in a frame, a read that comes back means the cookie is back: the page reloads", async () => {
  makePage({ framed: true });
  Bar.boot();
  await logOut();
  page.group.classList.add("is-open");
  page.win.fire("focus");
  await flush();
  assert.equal(page.loc.reloads, 1);
});

test("signed out in a frame, a refused read neither reloads nor reports an outage", async () => {
  makePage({ framed: true });
  Bar.boot();
  await logOut();
  routes["GET /modulation/session_status"] = 403;
  page.group.classList.add("is-open");
  page.win.fire("focus");
  await flush();
  assert.equal(page.loc.reloads, 0);
  assert.deepEqual(errors(), []);
  assert.equal(matrixStatus(), "signed out here");
});

// --- Hard refresh ------------------------------------------------------------

test("in a frame, Hard refresh with the page refused does not reload, and says why", async () => {
  makePage({ framed: true });
  ResetInFrame.boot();
  routes[`GET ${page.loc.href.replace(ORIGIN, "")}`] = 403;
  page.box.fire("click", { target: buttonIn(page.box, "hard-refresh") });
  await flush();
  assert.equal(page.loc.reloads, 0);
  assert.equal(errors().length, 1);
  assert.match(errors()[0][1], /Hard refresh stopped: .*HTTP 403/);
});

test("in a frame, Hard refresh with the page back reloads", async () => {
  makePage({ framed: true });
  ResetInFrame.boot();
  page.box.fire("click", { target: buttonIn(page.box, "hard-refresh") });
  await flush();
  assert.equal(page.loc.reloads, 1);
});

test("in a tab, Hard refresh reloads even when the page was refused", async () => {
  makePage({ framed: false });
  ResetInTab.boot();
  routes[`GET ${page.loc.href.replace(ORIGIN, "")}`] = 403;
  page.box.fire("click", { target: buttonIn(page.box, "hard-refresh") });
  await flush();
  assert.equal(page.loc.reloads, 1);
  assert.deepEqual(errors(), []);
});

// --- Purge -------------------------------------------------------------------

test("in a frame, Purge does not reload: its box says what it did and offers Sign in again", async () => {
  makePage({ framed: true });
  ResetInFrame.boot();
  await purge();
  assert.deepEqual(page.fetched, ["DELETE /session", "POST /fourier/logout", "POST /modulation/purge"]);
  assert.equal(page.loc.reloads, 0);
  assert.equal(page.confirmBox.hidden, false);
  assert.equal(page.confirmBox.dataset.purged, "1");
  assert.match(page.confirmBox.innerHTML, /data-act="purge-again"/);
});

test("in a tab, Purge reloads", async () => {
  makePage({ framed: false });
  ResetInTab.boot();
  await purge();
  assert.equal(page.loc.reloads, 1);
});

test("in a frame, Purge tells the bar, which says signed out here too", async () => {
  makePage({ framed: true });
  Bar.boot();
  ResetInFrame.boot();
  await purge();
  assert.equal(page.loc.reloads, 0);
  assert.equal(matrixStatus(), "signed out here");
  assert.match(matrixControls(), /data-act="matrix-again"/);
});

// --- the hold ----------------------------------------------------------------

async function signedOutInFrame() {
  makePage({ framed: true });
  Bar.boot();
  await logOut();
  page.group.classList.remove("is-open");
  page.bar.classList.remove("is-settled");
}

test("signed out in a frame, a click on a booru link is held and the panel opens on Sign in again", async () => {
  await signedOutInFrame();
  let pageHandler = 0;
  page.doc.addEventListener("click", () => { pageHandler += 1; });
  const e = page.doc.navigate(navEvent("click", link("/posts/7")));
  assert.equal(e.defaultPrevented, true);
  assert.equal(e.stopped, true);
  assert.equal(pageHandler, 0, "the page's own click handlers never see it");
  assert.equal(page.group.classList.contains("is-open"), true);
  assert.equal(page.toggle.getAttribute("aria-expanded"), "true");
  assert.equal(page.bar.querySelector('[data-act="matrix-again"]').focused, 1);
  assert.equal(page.loc.reloads, 0);
});

test("signed out in a frame, the search and any form submitted to the booru are held", async () => {
  await signedOutInFrame();
  const search = new El({ action: "/posts", method: "get" });
  assert.equal(page.doc.navigate(navEvent("submit", search)).defaultPrevented, true);
  const noAction = new El();
  assert.equal(page.doc.navigate(navEvent("submit", noAction)).defaultPrevented, true);
  assert.equal(page.group.classList.contains("is-open"), true);
});

test("signed out in a frame, what opens elsewhere is not held", async () => {
  await signedOutInFrame();
  const cases = {
    "a new tab by target": navEvent("click", link("/posts/7", { target: "_blank" })),
    "a new tab by ctrl": navEvent("click", link("/posts/7"), { ctrlKey: true }),
    "a new tab by meta": navEvent("click", link("/posts/7"), { metaKey: true }),
    "a new window by shift": navEvent("click", link("/posts/7"), { shiftKey: true }),
    "the middle button": navEvent("click", link("/posts/7"), { button: 1 }),
    "a download": navEvent("click", link("/data/a.png", { download: "" })),
    "another site": navEvent("click", link("https://elsewhere.test/x")),
    "a jump on this page": navEvent("click", link("#comments")),
    "a bare # link": navEvent("click", link("#")),
    "this page's address with an empty jump": navEvent("click", link("/posts?tags=a#")),
    "a form to a new tab": navEvent("submit", new El({ action: "/posts", target: "_blank" })),
    "a form to another site": navEvent("submit", new El({ action: "https://elsewhere.test/search" })),
    "not a link at all": navEvent("click", new El()),
  };
  for (const [name, e] of Object.entries(cases)) {
    assert.equal(page.doc.navigate(e).defaultPrevented, false, name);
  }
  assert.equal(page.group.classList.contains("is-open"), false);
});

test("a submit button's own target and action decide for it", async () => {
  await signedOutInFrame();
  const form = new El({ action: "/posts" });
  assert.equal(page.doc.navigate(navEvent("submit", form, { submitter: new El({ formtarget: "_blank" }) })).defaultPrevented, false);
  assert.equal(page.doc.navigate(navEvent("submit", new El({ action: "https://elsewhere.test/" }), { submitter: new El({ formaction: "/posts" }) })).defaultPrevented, true);
});

test("before sign-out, and in a tab after it, nothing is held", async () => {
  makePage({ framed: true });
  Bar.boot();
  assert.equal(page.doc.navigate(navEvent("click", link("/posts/7"))).defaultPrevented, false);
  makePage({ framed: false });
  Bar.boot();
  await logOut();
  assert.equal(page.doc.navigate(navEvent("click", link("/posts/7"))).defaultPrevented, false);
});

test("after Purge in a frame, a click on a booru link is held too", async () => {
  makePage({ framed: true });
  Bar.boot();
  ResetInFrame.boot();
  await purge();
  assert.equal(page.doc.navigate(navEvent("click", link("/posts/7"))).defaultPrevented, true);
  assert.equal(page.loc.reloads, 0);
});
