// FOURIER'S TOUR, one engine for every page she guides (coordinator #1142,
// 2026-12-12; first built for the Creator Identity dashboard, operator
// 2026-11-05; redesigned for #1727, 2026-12-13). A page brings its steps and
// its names; this draws and runs them. Its callers: the Modulation guide
// (fourier_guide.js, the posts list and a post's page) and the Creator
// Identity dashboard (creator_identity.js).
//
// No panel. While she guides, the page is dimmed and her box floats beside
// the part it is about, her avatar in it (fourier_tour_model.js places it).
// Three modes, stepped by the page's button through press() (nextMode):
//
//   - HIGHLIGHT, the first press: every part the tour covers is lit through
//     the dim. Selecting one opens that part's box.
//   - TOUR, the second press (or the first-visit offer, start()): her steps
//     one after another, each part lit in turn.
//   - a third press, Escape, or a click on anything no step is about leaves.
//     That click only leaves: a clear layer over the dim takes it, so
//     nothing under it acts. The layer has holes for what must still work:
//     the page's buttons always, and in a tour the part she is on, which the
//     viewer may use (the dashboard's name tour has them tick and send).
//
// A PAUSABLE tour (guide mode, #1142) never loses the viewer's place: leaving
// pauses it at its step; every step shown is handed to onStep, so a reload or
// another page resumes there; Skip becomes "Don't show this again". A tour
// that is not pausable skips on Escape, as it always has.
//
// A step: { target, lines, partLines, next, record } (creator_identity_model.js
// says more). target names the page's [stepAttr] it is about, null for none; a
// page that finds its parts another way passes locate(target). partLines,
// when given, are what the part's box says in highlight mode, where a tour's
// closing words would be out of place.
//
// Motion is finite and only on change: the dim fades in, the box glides to
// its next part, her lines fade in one by one. With data-fourier-animations
// "off" or prefers-reduced-motion, each appears in place. Nothing runs at
// rest: the scroll and resize listeners exist only while she guides.
//
// Nothing here pushes the page about: the dim and the box are fixed over it,
// and a lit part is a hole in the dim plus an outline.
import Notice from "./notice";
import { FIRST_BUBBLE_MS, bubbleWait, placeBox, clearSpot, hitTarget, holeRects, nextMode, catchPath } from "./fourier_tour_model";

const SVG = "http://www.w3.org/2000/svg";
const HOLE_PAD = 6;
const GLIDE_MS = 260;
let instances = 0;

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

// Motion is asked each time, since the dock's switch can change it live.
const still = () => document.documentElement.getAttribute("data-fourier-animations") === "off" ||
  Boolean(window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches);

const rectOf = (el) => {
  if (!el) { return null; }
  const r = el.getBoundingClientRect();
  return r.width || r.height ? r : null;
};

// A tour over `root`.
//
// @param root [Element] the page part whose [stepAttr] elements the steps name
// @param portrait [String] her portrait's address
// @param steps [Function] (tour, offer) -> the tour's steps
// @param onEnd [Function] (tour, how): the tour ended "done" or "skipped"
// @param stepAttr [String] the attribute naming a step's target
// @param litAttr [String] the attribute set on every lit part
// @param dockClass [String] the box's class; its buttons' row is
//   `${dockClass}-actions`
// @param locate [Function] (target) -> the element a step is about, or null
// @param pausable [Boolean] leaving pauses the tour at its step (see above)
// @param onStep [Function] (tour, at): a pausable tour showed step `at`
// @param triggers [Function] () -> the buttons that press(); they stay lit
//   through the dim and take their own clicks
// @param overview [Array<String>] her lines on entering highlight mode
// @return [Object] press(tour, at), start(tour, offer, at), finish(how),
//   current() (the tour she is guiding, or null), hush() (stop her current
//   lines), relight() (find the lit parts again, after the page redrew them)
export function fourierTour({ root, portrait, steps, onEnd, stepAttr = "data-guide-step", litAttr = "data-guide-lit", dockClass = "fourier-tour", locate = null, pausable = false, onStep = null, triggers = () => [], overview }) {
  instances += 1;
  const maskId = `fourier-dim-mask-${instances}`;

  const dim = document.createElementNS(SVG, "svg");
  dim.setAttribute("class", "fourier-dim");
  dim.setAttribute("aria-hidden", "true");
  dim.innerHTML = `<defs><mask id="${maskId}"><rect width="100%" height="100%" fill="white"/><g data-holes></g></mask></defs><rect class="fourier-dim-fill" width="100%" height="100%" mask="url(#${maskId})"/>`;
  dim.style.display = "none";
  const holes = dim.querySelector("[data-holes]");
  const catcher = document.createElement("div");
  catcher.className = "fourier-dim-catch";
  catcher.hidden = true;

  const dock = document.createElement("div");
  dock.className = `${dockClass} fourier-box`;
  dock.hidden = true;
  dock.setAttribute("role", "dialog");
  dock.setAttribute("aria-label", "Fourier's guide");
  dock.innerHTML = `
    <button type="button" class="fourier-box-close" data-tour-close aria-label="Leave the guide${pausable ? ". It keeps your place." : ""}" title="Leave the guide${pausable ? ". It keeps your place." : ""}">&times;</button>
    <aside class="fc-say" aria-label="Fourier-chan" aria-live="polite"></aside>
    <div class="${dockClass}-actions fourier-box-actions">
      <button type="button" class="button-outline-primary button-sm" data-tour-skip></button>
      <button type="button" class="button-primary button-sm" data-tour-next></button>
    </div>`;
  document.body.append(dim, catcher, dock);
  const say = dock.querySelector(".fc-say");
  const next = dock.querySelector("[data-tour-next]");
  const skip = dock.querySelector("[data-tour-skip]");

  // mode: idle, highlight or tour. In highlight, `part` is the step whose box
  // is open (null: her overview); in tour, `at` is the step shown.
  let mode = "idle";
  let run = null; // { tour, steps, at, part, timers }
  let placed = null; // where the box was last put
  let painting = false;

  const find = (target) => {
    if (!target) { return null; }
    return locate ? locate(target) : root.querySelector(`[${stepAttr}="${target}"]`);
  };
  const parts = () => run.steps.map((step) => find(step.target));
  const lit = () => {
    if (mode === "highlight") { return parts().filter(Boolean); }
    return [find(run.steps[run.at].target)].filter(Boolean);
  };
  const unlight = () => document.querySelectorAll(`[${litAttr}]`).forEach((el) => el.removeAttribute(litAttr));
  // The part her box is beside: the tour's step, or the part picked in
  // highlight mode; none for her overview or a step about nothing.
  const anchor = () => {
    if (mode === "tour") { return find(run.steps[run.at].target); }
    return run.part === null ? null : find(run.steps[run.part].target);
  };

  // Cut the holes and put the box beside its part. Runs on change and on
  // scroll or resize while she guides, never on a clock.
  const paint = () => {
    if (mode === "idle") { return; }
    const view = { width: document.documentElement.clientWidth, height: document.documentElement.clientHeight };
    const buttons = triggers().map(rectOf);
    const shown = [...lit().map(rectOf), ...buttons];
    const usable = mode === "tour" ? [rectOf(anchor()), ...buttons] : buttons;
    catcher.style.clipPath = `path(evenodd, "${catchPath(view, holeRects(usable, view, HOLE_PAD))}")`;
    holes.replaceChildren(...holeRects(shown, view, HOLE_PAD).map((h) => {
      const r = document.createElementNS(SVG, "rect");
      Object.entries({ x: h.x, y: h.y, width: h.width, height: h.height, rx: 6, fill: "black" }).forEach(([k, v]) => r.setAttribute(k, v));
      return r;
    }));
    const size = { width: dock.offsetWidth, height: dock.offsetHeight };
    const at = run.part === null && mode === "highlight"
      ? clearSpot(size, view, lit().map(rectOf), buttons)
      : placeBox(rectOf(anchor()), size, view);
    dock.style.left = `${Math.round(at.left)}px`;
    dock.style.top = `${Math.round(at.top)}px`;
    placed = at;
  };
  const repaint = () => {
    if (painting) { return; }
    painting = true;
    requestAnimationFrame(() => { painting = false; paint(); });
  };

  // The box glides from where it was to its new part, unless motion is off.
  const glide = (from) => {
    if (!from || still()) { return; }
    const dx = from.left - placed.left;
    const dy = from.top - placed.top;
    if (Math.abs(dx) < 1 && Math.abs(dy) < 1) { return; }
    dock.animate([{ transform: `translate(${dx}px, ${dy}px)` }, { transform: "none" }], { duration: GLIDE_MS, easing: "cubic-bezier(.2,.8,.2,1)" });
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

  // Her lines, said one after another as on the sign-in pages: every bubble
  // holds its place from the start and only fades in, and the avatar moves
  // down to the one she is saying. Still: all at once.
  const speak = (lines) => {
    run.timers.forEach(clearTimeout);
    run.timers = [];
    say.removeAttribute("data-fc-play");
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
    if (still()) {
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
        if (!still()) { av.animate([{ transform: `translateY(${dy}px)` }, { transform: "translateY(0)" }], { duration: 280, easing: "cubic-bezier(.2,.8,.2,1)" }); }
      } else {
        av.removeAttribute("data-fc-pending");
      }
      rows[n].removeAttribute("data-fc-pending");
      if (n + 1 < rows.length) { run.timers.push(setTimeout(() => line(n + 1), bubbleWait(rows[n].textContent))); }
    };
    run.timers.push(setTimeout(() => line(0), FIRST_BUBBLE_MS));
  };

  const button = (el, text) => {
    el.hidden = !text;
    el.textContent = text || "";
  };

  // Draw the current state: what is lit, her lines, her buttons, where the
  // box sits. `scroll` brings the box's part into view first.
  const show = ({ scroll }) => {
    const from = dock.hidden ? null : placed;
    unlight();
    lit().forEach((el) => el.setAttribute(litAttr, ""));
    const part = anchor();
    if (scroll && part) { part.scrollIntoView({ block: "center", behavior: still() ? "auto" : "smooth" }); }
    if (mode === "tour") {
      const step = run.steps[run.at];
      button(skip, pausable ? "Don't show this again" : "Skip tour");
      button(next, step.next);
      speak(step.lines);
      if (pausable && onStep) { onStep(run.tour, run.at); }
    } else if (run.part === null) {
      button(skip, null);
      button(next, "Start the tour");
      speak(overview);
    } else {
      const step = run.steps[run.part];
      button(skip, "All parts");
      button(next, "Tour from here");
      speak(step.partLines || step.lines);
    }
    dock.hidden = false;
    paint();
    glide(from);
  };

  const open = (tour, offer) => {
    if (mode === "idle") {
      dim.style.display = "";
      catcher.hidden = false;
      dim.removeAttribute("data-on");
      // The dim fades in from the frame after it is shown; still, it is there.
      if (still()) { dim.setAttribute("data-on", ""); } else { requestAnimationFrame(() => dim.setAttribute("data-on", "")); }
      document.addEventListener("scroll", repaint, { capture: true, passive: true });
      window.addEventListener("resize", repaint, { passive: true });
    }
    if (run) { run.timers.forEach(clearTimeout); }
    run = { tour, steps: steps(tour, offer), at: 0, part: null, timers: [] };
  };

  // Leave: a tour that ended is handed to onEnd; null leaves it where it was
  // (a pausable tour's onStep already saved the step).
  function finish(how) {
    if (mode === "idle") { return; }
    const { tour } = run;
    run.timers.forEach(clearTimeout);
    run = null;
    mode = "idle";
    placed = null;
    unlight();
    holes.replaceChildren();
    dim.style.display = "none";
    catcher.hidden = true;
    dim.removeAttribute("data-on");
    dock.hidden = true;
    document.removeEventListener("scroll", repaint, { capture: true });
    window.removeEventListener("resize", repaint);
    if (how) { onEnd(tour, how); }
  }

  // Escape leaves (a tour that is not pausable skips, as it always has),
  // never when a dialog is open, whose Escape it is.
  document.addEventListener("keydown", (e) => {
    if (mode !== "idle" && e.key === "Escape" && !document.querySelector("dialog[open]")) {
      finish(mode === "tour" && !pausable ? "skipped" : null);
    }
  });

  // The tour itself, at step `at` (the first-visit offer passes offer true).
  const start = (tour, offer, at = 0) => {
    open(tour, offer);
    mode = "tour";
    run.at = Math.min(Math.max(0, at), run.steps.length - 1);
    show({ scroll: true });
  };

  const highlight = (tour) => {
    open(tour, false);
    mode = "highlight";
    show({ scroll: false });
  };

  // The page's button: light the parts, then the tour, then leave. Another
  // tour's button lights that tour's parts.
  const press = (tour, at = 0) => {
    const step = run && run.tour !== tour ? "highlight" : nextMode(mode);
    if (step === "highlight") { highlight(tour); } else if (step === "tour") { start(tour, false, at); } else { finish(null); }
  };

  // The layer takes every click outside its holes: a step's part opens its
  // box (in a tour, it moves the tour there), anything else leaves.
  catcher.addEventListener("click", (e) => {
    const point = { x: e.clientX, y: e.clientY };
    const hit = hitTarget(point, parts().map(rectOf));
    if (hit < 0) {
      finish(null);
    } else if (mode === "tour") {
      run.at = hit;
      show({ scroll: false });
    } else {
      run.part = hit;
      show({ scroll: false });
    }
  });

  next.addEventListener("click", () => {
    if (mode === "highlight") {
      start(run.tour, false, run.part === null ? 0 : run.part);
    } else if (run.at + 1 < run.steps.length) {
      run.at += 1;
      show({ scroll: true });
    } else {
      finish(run.steps[run.at].record ? "done" : null);
    }
  });
  skip.addEventListener("click", () => {
    if (mode === "highlight") {
      run.part = null;
      show({ scroll: false });
    } else {
      finish("skipped");
    }
  });
  dock.querySelector("[data-tour-close]").addEventListener("click", () => finish(null));

  return {
    press,
    start,
    finish,
    current: () => (run ? run.tour : null),
    hush: () => { if (run) { run.timers.forEach(clearTimeout); } },
    relight: () => {
      if (mode === "idle") { return; }
      unlight();
      lit().forEach((el) => el.setAttribute(litAttr, ""));
      repaint();
    },
  };
}
