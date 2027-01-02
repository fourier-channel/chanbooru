import Notice from "../../../javascript/src/javascripts/notice";
import { isFramed, askParentToSignIn, reloadIfItLoads, askOutcomeLine, signedOutLines } from "./framed_session";

// Hard refresh and purge: the rectangle at the right end of the Modulation
// header (operator, 2026-10-03). Markup and the reasons are in
// modulation_navbar_component.html.erb.
//
// HARD REFRESH fetches the page and every same-origin file it loaded past the
// browser's cache, then reloads onto the fresh copies -- Ctrl+Shift+R, from a
// button, which matters because inside Technetium's frame the browser's own
// reload belongs to the parent page.
//
// PURGE signs out of the booru and of the gate's session on this host, has the
// server expire the gate's cookie and send Clear-Site-Data for this origin's
// cache and storage, clears what script can reach itself (in case the header is
// not honoured), and reloads. It asks first, in place.
//
// IN A FRAME neither reloads onto a page the edge will challenge (board
// #4877): without the gate's cookie the edge answers with a challenge that
// cannot be drawn in a frame, and the panel is left on the browser's
// "refused to connect" page. So framed, Purge says what it did in place and
// offers the way back in (framed_session.js), and Hard refresh reloads only
// once the page itself came back.

const csrf = () => document.querySelector('meta[name="csrf-token"]')?.content || "";

const framed = isFramed(window);
const esc = (s) => String(s).replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));

function hardRefresh() {
  const urls = [location.href];
  for (const e of performance.getEntriesByType?.("resource") || []) {
    if (e.name.startsWith(`${location.origin}/`)) { urls.push(e.name); }
  }
  Promise.all(urls.map((u) => fetch(u, { cache: "reload", credentials: "same-origin" }).catch(() => null)))
    .then(([page]) => {
      if (!framed || page?.ok) { location.reload(); return; }
      Notice.error(`Hard refresh stopped: this page did not come back from the booru (${page ? `HTTP ${page.status}` : "no answer"}), and reloading would leave this panel on an error page. Try again in a moment.`);
    });
}

// Framed, after Purge: what it did, and the way back in, in the confirm box.
function showPurged(confirmBox, origins, failed, phase = "out", line = null) {
  const busy = phase === "asking" || phase === "checking";
  const paragraphs = [
    ...signedOutLines("purge"),
    ...(failed.length ? [`These steps did not finish: ${failed.join("; ")}.`] : []),
    ...(line ? [line] : []),
  ];
  confirmBox.dataset.purged = "1";
  confirmBox.hidden = false;
  confirmBox.innerHTML = paragraphs.map((p) => `<p>${esc(p)}</p>`).join("") +
    `<div class="modnav-reset-row">${busy ? `<span>${phase === "asking" ? "Asking Technetium..." : "Checking..."}</span>`
      : '<button type="button" class="modnav-reset-go" data-act="purge-again">Sign in again</button>' +
        (phase === "said" ? '<button type="button" data-act="purge-check">Check again</button>' : "")}</div>`;
  const again = (next) => showPurged(confirmBox, origins, failed, next.phase, next.line);
  confirmBox.onclick = (e) => {
    const act = e.target.closest("[data-act]")?.dataset.act;
    if (act === "purge-again") {
      again({ phase: "asking" });
      askParentToSignIn(window, origins).then((answer) => {
        if (!answer.ok) { again({ phase: "said", line: askOutcomeLine(answer) }); return; }
        again({ phase: "checking" });
        reloadIfItLoads(window).then((loaded) => { if (!loaded) { again({ phase: "said", line: askOutcomeLine(answer, false) }); } });
      });
    } else if (act === "purge-check") {
      again({ phase: "checking" });
      reloadIfItLoads(window).then((loaded) => { if (!loaded) { again({ phase: "said", line }); } });
    }
  };
}

async function purge(confirmBox, origins) {
  const post = (url, method = "POST") => fetch(url, {
    method,
    credentials: "same-origin",
    headers: { "X-CSRF-Token": csrf(), Accept: "application/json" },
  });
  const failed = [];
  // Each step on its own: a failure in one must not keep the others from
  // running, and must be said rather than swallowed.
  for (const [label, run] of [
    ["sign out of the booru", () => post("/session", "DELETE")],
    ["end the gate's session", () => post("/fourier/logout")],
    ["clear this site's data on the server's side", () => post("/modulation/purge")],
  ]) {
    try {
      const r = await run();
      if (!r.ok && r.status !== 303 && r.status !== 302) { failed.push(`${label} (HTTP ${r.status})`); }
    } catch {
      failed.push(`${label} (no answer)`);
    }
  }
  try { localStorage.clear(); } catch { /* storage disabled: nothing to clear */ }
  try { sessionStorage.clear(); } catch { /* same */ }
  for (const c of document.cookie ? document.cookie.split(";") : []) {
    const name = c.split("=")[0].trim();
    if (name) { document.cookie = `${name}=; Max-Age=0; path=/`; }
  }
  try {
    if (window.caches) { await Promise.all((await caches.keys()).map((k) => caches.delete(k))); }
  } catch { /* Cache API unavailable here: the server's Clear-Site-Data covers it */ }
  if (framed) {
    document.dispatchEvent(new CustomEvent("chanbooru:signed-out"));
    showPurged(confirmBox, origins, failed);
    return;
  }
  if (failed.length) {
    Notice.error(`Purge finished, but these steps did not: ${failed.join("; ")}. Purge again, or sign out from Manage Session.`);
    setTimeout(() => location.reload(), 4000);
    return;
  }
  location.reload();
}

function boot() {
  const box = document.querySelector(".modnav-reset");
  if (!box || box.dataset.booted) { return; }
  box.dataset.booted = "1";
  const confirmBox = box.querySelector(".modnav-reset-confirm");
  const purgeBtn = box.querySelector('[data-act="purge"]');
  let origins = [];
  try { origins = JSON.parse(box.dataset.frameOrigins || "[]"); } catch { /* none: the ask goes nowhere and says so */ }

  // Once purged in a frame the box is the panel's only account of what
  // happened, so it stays up.
  const close = () => { if (!confirmBox.dataset.purged) { confirmBox.hidden = true; } };
  box.addEventListener("click", (e) => {
    const act = e.target.closest("[data-act]")?.dataset.act;
    if (act === "hard-refresh") { hardRefresh(); }
    if (act === "purge" && !confirmBox.dataset.purged) {
      confirmBox.hidden = !confirmBox.hidden;
      if (!confirmBox.hidden) { confirmBox.querySelector('[data-act="purge-cancel"]').focus(); }
    }
    if (act === "purge-cancel") { close(); purgeBtn.focus(); }
    if (act === "purge-go") {
      e.target.disabled = true;
      e.target.textContent = "Purging...";
      purge(confirmBox, origins);
    }
  });
  document.addEventListener("keydown", (e) => { if (e.key === "Escape" && !confirmBox.hidden) { close(); purgeBtn.focus(); } });
  document.addEventListener("click", (e) => { if (!confirmBox.hidden && !box.contains(e.target)) { close(); } });
}

$(document).ready(boot);

export default { boot };
