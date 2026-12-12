// FOURIER'S TOUR, one engine for every page she guides (coordinator #1142,
// 2026-12-12; first built for the Creator Identity dashboard, operator
// 2026-11-05). A page brings its steps and its names; this draws and runs
// them:
//
//   - her dock, fixed over the page, with Skip and Next;
//   - her lines for a step, said one after another as on the sign-in pages
//     (fourier_tour_model.js has the timing);
//   - the step's part of the page, lit by an outline and brought into view;
//   - Escape skips, unless a dialog is open;
//   - how the tour ended, handed to the page's onEnd (saveTour below keeps it
//     in the viewer's ModulationSetting "tours").
//
// A PAUSABLE tour (guide mode, #1142) never loses the viewer's place: its
// dock has a close button, and closing it (or Escape) pauses the tour at its
// step; every step shown is handed to onStep, so a reload or another page
// resumes there; Skip becomes "Don't show this again". start() takes the step
// to resume at.
//
// A step: { target, lines, next, record } (creator_identity_model.js says
// more). target names the page's [stepAttr] it is about, null for none; a
// page that finds its parts another way passes locate(target).
//
// Nothing here pushes the page about: the dock floats over it and a lit step
// is an outline.
import Notice from "./notice";
import { FIRST_BUBBLE_MS, bubbleWait } from "./fourier_tour_model";

// How a tour ended ("done" or "skipped"), kept in the viewer's
// ModulationSetting "tours" through the endpoint every Modulation view choice
// uses. keepalive lets the save outlive a page that is being left.
export function saveTour(tour, ended, { keepalive = false } = {}) {
  return fetch("/modulation/settings", {
    method: "PATCH",
    headers: {
      "X-CSRF-Token": (document.querySelector('meta[name="csrf-token"]') || {}).content || "",
      "Content-Type": "application/json",
      Accept: "application/json",
    },
    credentials: "same-origin",
    keepalive,
    body: JSON.stringify({ tours: { [tour]: ended } }),
  }).then((r) => {
    if (!r.ok) { throw new Error(`HTTP ${r.status}`); }
  }).catch(() => Notice.error("Could not save how this tour ended, so Fourier may offer it again. Reload the page and finish or skip it once more."));
}

// A tour over `root`.
//
// @param root [Element] the page part whose [stepAttr] elements the steps name
// @param portrait [String] her portrait's address
// @param steps [Function] (tour, offer) -> the tour's steps
// @param onEnd [Function] (tour, how): the tour ended "done" or "skipped"
// @param stepAttr [String] the attribute naming a step's target
// @param litAttr [String] the attribute set on the lit target
// @param dockClass [String] the dock's class; its buttons' row is
//   `${dockClass}-actions`
// @param locate [Function] (target) -> the element a step is about, or null
// @param pausable [Boolean] closing pauses the tour at its step (see above)
// @param onStep [Function] (tour, at): a pausable tour showed step `at`
// @return [Object] start(tour, offer, at), finish(how), current() (the running
//   tour's name, or null), hush() (stop her current lines), relight() (light
//   the current step's part again, after the page redrew it)
export function fourierTour({ root, portrait, steps, onEnd, stepAttr = "data-guide-step", litAttr = "data-guide-lit", dockClass = "fourier-tour", locate = null, pausable = false, onStep = null }) {
  const reduced = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;

  const dock = document.createElement("div");
  dock.className = dockClass;
  dock.hidden = true;
  dock.innerHTML = `
    ${pausable ? `<button type="button" class="${dockClass}-close" data-tour-close aria-label="Close the tour. It keeps your place." title="Close. The tour keeps your place.">&times;</button>` : ""}
    <aside class="fc-say" aria-label="Fourier-chan" aria-live="polite"></aside>
    <div class="${dockClass}-actions">
      <button type="button" class="button-outline-primary button-sm" data-tour-skip>${pausable ? "Don't show this again" : "Skip tour"}</button>
      <button type="button" class="button-primary button-sm" data-tour-next></button>
    </div>`;
  document.body.append(dock);
  const say = dock.querySelector(".fc-say");
  const next = dock.querySelector("[data-tour-next]");

  let run = null; // { tour, steps, at, timers }

  const unlight = () => root.querySelectorAll(`[${litAttr}]`).forEach((el) => el.removeAttribute(litAttr));
  const find = (target) => {
    if (!target) { return null; }
    return locate ? locate(target) : root.querySelector(`[${stepAttr}="${target}"]`);
  };
  const light = ({ scroll }) => {
    unlight();
    const target = find(run.steps[run.at].target);
    if (!target) { return; }
    target.setAttribute(litAttr, "");
    if (scroll) { target.scrollIntoView({ block: "center", behavior: reduced ? "auto" : "smooth" }); }
  };
  const avatar = () => {
    const av = document.createElement("div");
    av.className = "fc-av";
    av.setAttribute("aria-hidden", "true");
    const img = document.createElement("img");
    img.src = portrait;
    img.alt = "";
    av.append(img);
    return av;
  };

  // Her lines for one step, said one after another as on the sign-in pages:
  // every bubble holds its place from the start and only fades in, and the
  // avatar moves down to the one she is saying.
  const speak = (lines) => {
    run.timers.forEach(clearTimeout);
    run.timers = [];
    say.replaceChildren(...lines.map((text) => {
      const line = document.createElement("div");
      line.className = "fc-line";
      const bubble = document.createElement("p");
      bubble.className = "fc-bubble";
      bubble.textContent = text;
      line.append(bubble);
      return line;
    }));
    const rows = [...say.children];
    const av = avatar();
    if (reduced) {
      rows.at(-1).setAttribute("data-speaks", "");
      rows.at(-1).prepend(av);
      return;
    }
    rows.forEach((row) => row.setAttribute("data-fc-pending", ""));
    av.setAttribute("data-fc-pending", "");
    say.setAttribute("data-fc-play", "");
    rows[0].prepend(av);
    rows[0].setAttribute("data-speaks", "");
    const line = (n) => {
      if (n > 0) {
        const from = av.getBoundingClientRect().top;
        rows[n - 1].removeAttribute("data-speaks");
        rows[n].prepend(av);
        rows[n].setAttribute("data-speaks", "");
        const dy = from - av.getBoundingClientRect().top;
        av.animate([{ transform: `translateY(${dy}px)` }, { transform: "translateY(0)" }], { duration: 280, easing: "cubic-bezier(.2,.8,.2,1)" });
      } else {
        av.removeAttribute("data-fc-pending");
      }
      rows[n].removeAttribute("data-fc-pending");
      if (n + 1 < rows.length) { run.timers.push(setTimeout(() => line(n + 1), bubbleWait(rows[n].textContent))); }
    };
    run.timers.push(setTimeout(() => line(0), FIRST_BUBBLE_MS));
  };

  const show = () => {
    const step = run.steps[run.at];
    light({ scroll: true });
    next.textContent = step.next;
    speak(step.lines);
    if (pausable && onStep) { onStep(run.tour, run.at); }
  };

  const finish = (how) => {
    const { tour } = run;
    run.timers.forEach(clearTimeout);
    run = null;
    unlight();
    dock.hidden = true;
    if (how) { onEnd(tour, how); }
  };

  const start = (tour, offer, at = 0) => {
    if (run) { finish(null); }
    const list = steps(tour, offer);
    run = { tour, steps: list, at: Math.min(Math.max(0, at), list.length - 1), timers: [] };
    dock.hidden = false;
    show();
  };

  next.addEventListener("click", () => {
    const step = run.steps[run.at];
    if (run.at + 1 < run.steps.length) {
      run.at += 1;
      show();
    } else {
      finish(step.record ? "done" : null);
    }
  });
  dock.querySelector("[data-tour-skip]").addEventListener("click", () => finish("skipped"));
  // A pausable tour's close keeps the step it was on (onStep saved it).
  const pause = () => finish(null);
  if (pausable) { dock.querySelector("[data-tour-close]").addEventListener("click", pause); }
  // Escape skips the tour on show (a pausable one pauses), never one meant
  // for an open dialog.
  document.addEventListener("keydown", (e) => {
    if (run && e.key === "Escape" && !dock.hidden && !document.querySelector("dialog[open]")) {
      if (pausable) { pause(); } else { finish("skipped"); }
    }
  });

  return {
    start,
    finish,
    current: () => (run ? run.tour : null),
    hush: () => { if (run) { run.timers.forEach(clearTimeout); } },
    relight: () => { if (run) { light({ scroll: false }); } },
  };
}
