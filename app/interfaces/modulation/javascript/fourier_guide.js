// Fourier's guide mode on the posts list and a post's page (coordinator #1142;
// Developer 2026-12-12, q-guide-first-visit). The page draws a hidden guide
// button (app/views/modulation/_guide_button) carrying its tour and how the
// viewer left it; this script shows the button and runs the tour with the
// shared engine (fourier_tour.js), its steps from fourier_guide_model.js.
//
//   - Never seen: offered once, by itself, with her offer first. Showing the
//     offer saves the tour at step 0, so it is not offered by itself again.
//   - The button's first press lights every part the guide covers; its
//     second starts the tour (coordinator #1727; fourier_tour.js has the
//     modes).
//   - Every step shown is saved, so a reload or another page never loses the
//     place; leaving (the close button, Escape, a click on nothing the guide
//     covers) pauses there, and the button reads "Resume the guide (step N
//     of M)".
//   - "Don't show this again" is skipped; finishing the last step is done.
//     The button plays either again from the start.
//
// Modulation only: the button exists in its views alone, and this acts only
// under its preset. The post page redraws its regions client-side, so the lit
// part is found again whenever it does.
import { fourierTour, saveTour } from "../../../javascript/src/javascripts/fourier_tour";
import { GUIDE_OVERVIEW, TARGETS, guideSteps, guideToOffer, savedAt, resumeAt, guideLabel } from "./fourier_guide_model";

function initGuide(button) {
  const tourName = button.dataset.guideTour;
  const searchable = button.dataset.guideSearchable === "true";
  let entry = null;
  try {
    entry = JSON.parse(button.dataset.guideState || "null");
  } catch (e) {
    entry = null; // an unreadable entry is a tour never seen
  }
  const total = guideSteps(tourName, { searchable, offer: false }).length;
  let offered = false;
  let lastSaved = null;

  const relabel = () => { button.textContent = guideLabel(entry, total); };

  const tour = fourierTour({
    root: document.body,
    portrait: button.dataset.portrait,
    steps: (name, offer) => guideSteps(name, { searchable, offer }),
    locate: (target) => (TARGETS[target] ? document.querySelector(TARGETS[target]) : null),
    pausable: true,
    dockClass: "fourier-guide",
    triggers: () => [button],
    overview: GUIDE_OVERVIEW,
    onStep: (name, at) => {
      entry = { at: savedAt(at, offered) };
      relabel();
      if (lastSaved === entry.at) { return; }
      lastSaved = entry.at;
      saveTour(name, entry);
    },
    onEnd: (name, how) => {
      entry = how;
      lastSaved = null;
      relabel();
      saveTour(name, how);
    },
  });

  button.hidden = false;
  relabel();
  button.addEventListener("click", () => {
    offered = false;
    tour.press(tourName, resumeAt(entry, total));
  });

  const root = document.getElementById("modulation-root");
  if (root && typeof MutationObserver === "function") {
    let queued = false;
    new MutationObserver(() => {
      if (queued || !tour.current()) { return; }
      queued = true;
      requestAnimationFrame(() => { queued = false; tour.relight(); });
    }).observe(root, { childList: true, subtree: true });
  }

  if (guideToOffer(entry)) {
    offered = true;
    tour.start(tourName, true);
  }
}

$(() => {
  if (document.body.dataset.preset !== "modulation") { return; }
  document.querySelectorAll("[data-guide-tour]").forEach(initGuide);
});

export default { initGuide };
