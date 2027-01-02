// The booru inside a frame (Technetium's booru panel) after a button drops
// the gate's cookie: Matrix Log Out, Discard and Purge.
//
// The edge challenges any booru page asked for without that cookie, and its
// challenge page refuses to be drawn in a frame, so a reload there leaves the
// panel on the browser's "refused to connect" page with no way back (board
// #4877). So framed, those buttons never load a page: they show the signed-out
// state in place, and "Sign in again" asks the frame's parent to sign the
// booru in by the exchange it already uses (/fourier/exchange, with its own
// Matrix token; the booru holds none). A plain tab still reloads.
//
// The ask, for the parent to answer (Technetium's half):
//   frame -> parent  { type: ASK }, posted once to each configured frame
//                    origin (Danbooru.config.frame_ancestor_origins), so only
//                    the real parent can read it
//   parent -> frame  { type: ANSWER, ok: true } once a fresh exchange has set
//                    the cookie, or { type: ANSWER, ok: false, reason } when it
//                    could not; posted to the booru's origin
// A parent that does not answer within ANSWER_WAIT_MS is said to have not
// answered, and the panel offers the sign-in window instead.
//
// THE TOKEN LINE. A Matrix session the gate cannot renew is one Technetium
// made by the exchange. Technetium renews its Matrix token shortly before it
// lapses and exchanges each new one at once, so while Technetium is open that
// session is replaced before its token runs out; when Technetium was asleep it
// does it on the way back. So inside Technetium the line never tells the
// person to sign out: it would not help and they do not have to.

export const ASK = "chanbooru:sign-in-again";
export const ANSWER = "chanbooru:signed-in";
export const ANSWER_WAIT_MS = 5000;

export function isFramed(win) {
  return win.top !== win.self;
}

// What the Matrix monitor reads once the cookie is gone. `expect` is the
// monitor's GO and stays; everything read from the cookie goes with it.
export function signedOutMatrix(m) {
  return { ...m, observed: null, linked: false, gate: null, digest: null, matrix_id: null, verified_at: null, info: null };
}

// Resolves to { answered, ok, reason }. Never rejects.
export function askParentToSignIn(win, origins, waitMs = ANSWER_WAIT_MS) {
  return new Promise((resolve) => {
    let timer = null;
    let onMessage = null;
    const settle = (result) => {
      win.removeEventListener("message", onMessage);
      win.clearTimeout(timer);
      resolve(result);
    };
    onMessage = (e) => {
      if (e.source !== win.parent || !origins.includes(e.origin)) { return; }
      const d = e.data;
      if (!d || typeof d !== "object" || d.type !== ANSWER) { return; }
      const ok = d.ok === true;
      settle({ answered: true, ok, reason: ok ? null : String(d.reason || "no reason given") });
    };
    win.addEventListener("message", onMessage);
    timer = win.setTimeout(() => settle({ answered: false, ok: false, reason: null }), waitMs);
    origins.forEach((origin) => win.parent.postMessage({ type: ASK }, origin));
  });
}

// The tooltip's line about the Matrix token. left, ago and renewsIn are the
// counters, already drawn.
export function matrixTokenLine({ renewable, lapsed, framed, left, ago, renewsIn }) {
  if (renewable) {
    return lapsed
      ? `Your Matrix token lapsed ${ago} ago; the gate renews it on your next request.`
      : `Your Matrix token has ${left} left and the gate renews it ${renewsIn} from now, on use.`;
  }
  if (framed) {
    return lapsed
      ? `The Matrix token this panel last read lapsed ${ago} ago. Technetium replaces it shortly before it lapses while Technetium is open, and on your return when it was asleep; this panel reads the new one when you come back to it.`
      : `Your Matrix token has ${left} left. Technetium replaces it with a new one shortly before it lapses, while Technetium is open.`;
  }
  return lapsed
    ? `Your Matrix token EXPIRED ${ago} ago and the gate cannot renew it: pictures from Matrix are refused until Technetium signs the booru in again, or you sign out of Matrix here and in again.`
    : `Your Matrix token has ${left} left and the gate cannot renew it. It came from Technetium, which replaces it shortly before it lapses while Technetium is open; with Technetium closed, sign out of Matrix here and in again before then, or pictures from Matrix will be refused.`;
}

// The token card's words after the token's life.
export function matrixTokenLife({ renewable, framed }) {
  if (renewable) { return "; the gate renews it on use."; }
  return framed
    ? "; Technetium replaces it shortly before it lapses, while Technetium is open."
    : "; Technetium replaces it while Technetium is open; otherwise sign out and in here.";
}

// What the panel says in place, framed, once the cookie is gone.
export function signedOutLines(after) {
  return [
    after === "purge"
      ? "Purged: you are signed out of the booru and of Matrix on the booru, and what the booru stored in this browser is gone."
      : "You signed out of Matrix on the booru.",
    "Technetium is still signed in to Matrix, and it signs the booru in again by itself the next time it renews its token, within about five minutes while it is open. Sign in again does it now.",
    "Until then, booru pages will not open in this panel.",
    "To stay signed out, sign out of Technetium.",
  ];
}

// Reloads only once a booru page has come back to this frame, so a frame
// with no cookie never navigates into the edge's challenge. Any booru GET
// stands for any other here: the edge decides on the cookie alone.
export function reloadIfItLoads(win, probe = "/modulation/session_status") {
  return win.fetch(probe, { credentials: "same-origin", cache: "no-store", headers: { Accept: "application/json" } })
    .then((r) => r.ok, () => false)
    .then((loads) => {
      if (loads) { win.location.reload(); }
      return loads;
    });
}

// Signed out in a frame, the page around the panel still has links, search and
// forms, and one click on any of them asks the edge for a booru page without
// the gate's cookie: the panel is back on "refused to connect" (board #4944).
// So while signed out, a click or submit that would load a booru page into
// THIS frame is held, and the caller shows the signed-out box instead. Given a
// click or submit event and the frame's location; true when it is held.
//
// Not held: a click that opens a new tab or window (a modifier key, a button
// other than the main one, a target other than _self, a download), a link to
// another site, and a jump within this same page. Back and forward cannot be
// held: the browser navigates without an event a page can cancel; nor can a
// script's own form.submit() or location change, which fire no event. A reload
// ends the hold by itself, because the script that holds runs anew.
export function heldNavigation(event, here) {
  const elsewhere = (target) => Boolean(target) && target !== "_self";
  const sameSite = (url) => url.origin === here.origin;
  if (event.type === "submit") {
    const form = event.target;
    const submitter = event.submitter;
    if (elsewhere(submitter?.getAttribute("formtarget") || form.getAttribute("target"))) { return false; }
    return sameSite(new URL(submitter?.getAttribute("formaction") || form.getAttribute("action") || here.href, here.href));
  }
  if (event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) { return false; }
  const link = event.target?.closest?.("a[href]");
  if (!link || elsewhere(link.getAttribute("target")) || link.hasAttribute("download")) { return false; }
  // A "#" always starts the fragment, so a link with one to this page's own
  // address is a jump within it, an empty one ("#") included: URL.hash is ""
  // for that, so the raw href is asked instead.
  const href = link.getAttribute("href");
  const url = new URL(href, here.href);
  const withoutJump = (u) => u.href.split("#")[0];
  if (href.includes("#") && withoutJump(url) === withoutJump(new URL(here.href))) { return false; }
  return sameSite(url);
}

// What the panel says after "Sign in again". `loaded` is whether the page
// came back afterwards (only asked after a yes).
export function askOutcomeLine({ answered, ok, reason }, loaded = true) {
  const after = "Check again reloads this panel once the booru opens in it.";
  if (!answered) {
    return `Technetium did not answer. It signs the booru in again by itself when it next renews its token, within about five minutes while it is open. ${after}`;
  }
  if (!ok) {
    return `Technetium could not sign the booru in: ${reason}. ${after}`;
  }
  return loaded ? "Signed in again." : `Technetium signed the booru in, but this panel still has no session. ${after}`;
}
