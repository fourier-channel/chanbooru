// The Creator Identity dashboard's script (creator_galleries/identity.html.erb;
// operator, 2026-11-05). Every form on the page works without it; it adds:
//
//   - POP OUT: after a warning, the dashboard in a menuless window of its
//     own (window.open popup=yes). While it is out, the main window shows a
//     note in its place. Its "Back to the main window" tells the opener and
//     closes; the opener also sees the window closed by its own frame (polled,
//     and asked again on focus). Either way the main window reloads, so it
//     shows what was done out there. When the opener never hears -- it was
//     reloaded itself, so it holds no handle on the window -- its Refresh
//     button and the note's link are the manual way back.
//   - THE SEARCH, in place: the Claim Pool grows by the rows the search
//     finds (fragment=pool), keeping the ticks already made.
//   - FOURIER'S TOURS (creator_identity_model.js, drawn by the shared
//     fourier_tour.js): the first tour never ended is offered on load. A
//     tour's button lights what that tour covers on its first press and
//     plays it on its second (coordinator #1727). How each ended is the
//     viewer's ModulationSetting "tours".
//
// Nothing here pushes the page about: the tour is a dim and a box fixed over
// the page, a lit step is a hole in the dim, and the only thing that hides the page's
// sections is the viewer's own Pop out.
import Notice from "./notice";
import { fourierTour, saveTour } from "./fourier_tour";
import { tourSteps, tourToOffer } from "./creator_identity_model";

const POPUP_NAME = "creator-identity";
const DOCK_MESSAGE = "creator-identity:dock";

// --- pop out --------------------------------------------------------------

function popOut(root) {
  const url = root.dataset.popoutUrl;
  const sections = root.querySelectorAll(":scope > section");
  const popped = root.querySelector("[data-identity-popped]");
  let popup = null;
  let watch = null;

  // Coming back reloads the page, which drops the listeners with it.
  const dock = () => {
    clearInterval(watch);
    window.location.reload();
  };
  const onMessage = (e) => {
    if (e.origin === window.location.origin && e.source === popup && e.data === DOCK_MESSAGE) { dock(); }
  };
  const checkClosed = () => { if (popup && popup.closed) { dock(); } };

  const open = () => {
    const w = 560;
    const h = Math.min(900, window.screen.availHeight || 900);
    const x = window.screenX + window.outerWidth - w - 24;
    const y = window.screenY + 24;
    popup = window.open(url, POPUP_NAME, `popup=yes,width=${w},height=${h},left=${Math.max(0, x)},top=${Math.max(0, y)}`);
    if (!popup) {
      Notice.error("Your browser blocked the pop-out window. Allow pop-ups for this site, then press Pop out again; the dashboard stays here meanwhile.");
      return;
    }
    sections.forEach((section) => { section.hidden = true; });
    // A tour under way goes with the dashboard: the window out there offers it.
    root.dispatchEvent(new CustomEvent("identity:popped"));
    popped.hidden = false;
    window.addEventListener("message", onMessage);
    watch = setInterval(checkClosed, 500);
    window.addEventListener("focus", checkClosed);
  };

  const dialog = document.createElement("dialog");
  dialog.className = "creator-identity-dialog";
  dialog.innerHTML = `
    <form method="dialog">
      <p><strong>Pop out the dashboard?</strong></p>
      <p>It opens in a small window of its own, with no menus, so you can keep it open beside the site.
      Press Back to the main window in it, or close it, and the dashboard comes back here.</p>
      <div class="creator-identity-dialog-actions">
        <button value="cancel" class="button-outline-primary">Cancel</button>
        <button value="go" class="button-primary">Pop out</button>
      </div>
    </form>`;
  root.append(dialog);
  dialog.addEventListener("close", () => { if (dialog.returnValue === "go") { open(); } });

  const button = root.querySelector("[data-identity-popout]");
  button.hidden = false;
  button.addEventListener("click", () => { dialog.returnValue = ""; dialog.showModal(); });
  root.querySelector("[data-identity-bring-back]").addEventListener("click", () => {
    if (popup && !popup.closed) { popup.close(); }
    dock();
  });
}

// The window the dashboard popped out into: its way back, and links to the
// rest of the site opened in the main window, so this one stays the dashboard.
function poppedOut(root) {
  let opener = null;
  try {
    opener = (window.opener && !window.opener.closed && window.opener.location.origin === window.location.origin) ? window.opener : null;
  } catch (e) {
    opener = null; // an opener on another origin is not the page that popped this out
  }
  if (!opener) { return; }

  const back = root.querySelector("[data-identity-dock]");
  back.hidden = false;
  back.addEventListener("click", () => {
    opener.postMessage(DOCK_MESSAGE, window.location.origin);
    opener.focus();
    window.close();
  });
  root.querySelectorAll("[data-identity-main-link]").forEach((link) => {
    link.addEventListener("click", (e) => {
      e.preventDefault();
      opener.location.href = link.href;
      opener.focus();
    });
  });
}

// --- the Claim Pool's search ------------------------------------------------

function search(root) {
  const form = root.querySelector("[data-identity-search]");
  const pool = root.querySelector("[data-identity-pool]");
  if (!form || !pool) { return; }
  const empty = root.querySelector("[data-identity-pool-empty]");
  const status = root.querySelector("[data-identity-search-status]");

  form.addEventListener("submit", (e) => {
    e.preventDefault();
    const params = new URLSearchParams(new FormData(form));
    const query = (params.get("creator_q") || "").trim();
    if (query.length < 2) {
      status.textContent = "Type at least two letters of the name, then search.";
      return;
    }
    params.set("fragment", "pool");
    status.textContent = "Searching...";
    fetch(`${form.action}?${params}`, { credentials: "same-origin", headers: { Accept: "text/html" } })
      .then((r) => {
        if (!r.ok) { throw new Error(`HTTP ${r.status}`); }
        return r.text();
      })
      .then((html) => {
        const found = document.createElement("template");
        found.innerHTML = html;
        const shown = new Set([...pool.querySelectorAll("[data-name]")].map((row) => row.dataset.name));
        const fresh = [...found.content.querySelectorAll("[data-name]")].filter((row) => !shown.has(row.dataset.name));
        pool.append(...fresh);
        if (empty) { empty.hidden = pool.children.length > 0; }
        const all = found.content.querySelectorAll("[data-name]").length;
        if (all === 0) {
          status.textContent = `No creator name matches "${query}". Try part of it, or the whole name with its prefix (4chan_${query}).`;
        } else if (fresh.length === 0) {
          status.textContent = `Everything matching "${query}" is already in the pool.`;
        } else {
          status.textContent = `Added ${fresh.length} to the pool: tick the ones that are yours.`;
        }
      })
      .catch(() => {
        status.textContent = "";
        Notice.error("The search did not answer. Press Search again; if it keeps failing, reload the page.");
      });
  });
}

// --- Fourier's tours ----------------------------------------------------------

function tours(root) {
  const ctx = {
    linked: root.dataset.claimant === "true",
    linkable: root.dataset.linkable === "true",
    directMatch: root.dataset.directMatch === "true",
    ready: root.dataset.ready === "true",
    slug: root.dataset.gallery,
  };
  const ended = { creator_name: root.dataset.tourCreatorName, oc: root.dataset.tourOc };
  const buttons = root.querySelectorAll("[data-identity-tour]");
  if (!buttons.length) { return; }

  const tour = fourierTour({
    root,
    portrait: root.dataset.portrait,
    steps: (name, offer) => tourSteps(name, ctx, { offer }),
    onEnd: (name, how) => {
      ended[name] = how;
      saveTour(name, how);
    },
    stepAttr: "data-identity-step",
    litAttr: "data-identity-lit",
    dockClass: "creator-identity-tour",
    triggers: () => [...buttons],
    overview: [
      "Everything this tour covers is lit up. Pick any of it and I'll explain.",
      "Press the tour's button again for the whole tour, step by step. Click anywhere else, or press Escape, to leave.",
    ],
  });
  root.addEventListener("identity:popped", () => { if (tour.current()) { tour.finish(null); } });

  // Sending a ticked name during the name tour is its end: she said so.
  const pool = root.querySelector("[data-identity-pool-form]");
  if (pool) {
    pool.addEventListener("submit", () => {
      if (tour.current() === "creator_name" && pool.querySelector("input[name='claim_tag[]']:checked:not([disabled])")) {
        tour.hush();
        saveTour("creator_name", "done", { keepalive: true });
      }
    });
  }

  buttons.forEach((button) => {
    button.hidden = false;
    button.addEventListener("click", () => tour.press(button.dataset.identityTour));
  });
  const offered = tourToOffer(ended, ctx);
  if (offered) { tour.start(offered, true); }
}

function initIdentity(root) {
  if (root.dataset.popout === "true") {
    poppedOut(root);
  } else if (typeof window.open === "function" && typeof HTMLDialogElement === "function") {
    popOut(root);
  }
  search(root);
  // The tour plays in one window: the main one, or the popped-out one.
  tours(root);
}

$(() => document.querySelectorAll("#creator-identity").forEach(initIdentity));

export default { initIdentity };
