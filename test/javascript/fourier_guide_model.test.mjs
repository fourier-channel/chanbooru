// Fourier's guide mode (fourier_guide_model.js): her steps on the posts list
// and a post's page, when she offers the tour by herself, and where the
// guide button resumes it. No DOM. Held to the Developer's answer
// (2026-12-12, q-guide-first-visit): offered once by itself, declining is
// remembered; and to onboarding-ux-law: a closed tour keeps its place.
import { test } from "node:test";
import assert from "node:assert/strict";
import { GUIDE_TOURS, GUIDE_OVERVIEW, TARGETS, guideSteps, guideToOffer, savedAt, resumeAt, guideLabel } from "../../app/interfaces/modulation/javascript/fourier_guide_model.js";

const everySteps = () => GUIDE_TOURS.flatMap((tour) => [true, false].flatMap((searchable) => [true, false].map((offer) => guideSteps(tour, { searchable, offer }))));

test("both tours exist, and every step names a known part of the page or none", () => {
  assert.deepEqual(GUIDE_TOURS, ["posts_index", "post_view"]);
  everySteps().flat().forEach((step) => {
    assert.ok(step.target === null || step.target in TARGETS, `unknown target ${step.target}`);
    assert.ok(step.lines.length >= 1 && step.lines.length <= 2, "one or two bubbles a step");
    assert.equal(typeof step.next, "string");
  });
});

test("only the last step ends the tour done", () => {
  everySteps().forEach((steps) => {
    assert.equal(steps.at(-1).record, true);
    assert.ok(steps.slice(0, -1).every((step) => !step.record));
  });
});

test("the offer opens a tour offered by itself, and never one started from the button", () => {
  GUIDE_TOURS.forEach((tour) => {
    const offered = guideSteps(tour, { searchable: true, offer: true });
    const pressed = guideSteps(tour, { searchable: true, offer: false });
    assert.equal(offered[0].target, null);
    assert.match(offered[0].lines.join(" "), /thirty seconds/);
    assert.deepEqual(offered.slice(1), pressed);
  });
});

test("where search is not drawn, the search and boards steps become one step on the sign-in line", () => {
  const withSearch = guideSteps("posts_index", { searchable: true, offer: false }).map((s) => s.target);
  const withSignin = guideSteps("posts_index", { searchable: false, offer: false }).map((s) => s.target);
  assert.deepEqual(withSearch.slice(0, 2), ["search", "boards"]);
  assert.deepEqual(withSignin.slice(0, 1), ["signin"]);
  assert.deepEqual(withSearch.slice(2), withSignin.slice(1));
});

test("offered by itself only when never seen", () => {
  assert.equal(guideToOffer(undefined), true);
  assert.equal(guideToOffer(null), true);
  [{ at: 0 }, { at: 4 }, "done", "skipped"].forEach((entry) => assert.equal(guideToOffer(entry), false, JSON.stringify(entry)));
});

test("a saved position counts real steps only, so the offer shown is step 0", () => {
  assert.equal(savedAt(0, true), 0);
  assert.equal(savedAt(3, true), 2);
  assert.equal(savedAt(3, false), 3);
});

test("the button resumes a paused tour at its step and starts any other at the beginning", () => {
  assert.equal(resumeAt({ at: 3 }, 8), 3);
  assert.equal(resumeAt({ at: 99 }, 8), 7);
  ["done", "skipped", undefined, { at: "3" }].forEach((entry) => assert.equal(resumeAt(entry, 8), 0));
  assert.equal(guideLabel({ at: 3 }, 8), "Resume the guide (step 4 of 8)");
  assert.equal(guideLabel({ at: 0 }, 8), "Guide");
  assert.equal(guideLabel("done", 8), "Guide");
});

test("her lines name nothing behind the curtain and stay ASCII", () => {
  const text = everySteps().flat().flatMap((step) => step.lines).join("\n");
  assert.doesNotMatch(text, /https?:|\d+\.\d+\.\d+\.\d+|:\d{2,5}\b/);
  assert.doesNotMatch(text, /[^\n -~]/);
});

// The guide redesign (coordinator #1727): a part picked in highlight mode says
// what it is, never the tour's closing words; her overview names how to start
// the tour and how to leave.
test("a part picked in highlight mode never says the tour is over", () => {
  everySteps().flat().forEach((step) => {
    const said = (step.partLines || step.lines).join(" ");
    assert.doesNotMatch(said, /That's the tour/, `${step.target} would close the tour in highlight mode`);
  });
  assert.match(GUIDE_OVERVIEW.join(" "), /Guide again/);
  assert.match(GUIDE_OVERVIEW.join(" "), /Escape/);
});

// The Developer, 2026-12-13 (#1727 item 1): the post page says that creator
// metadata is the creator's alone, and points at View as others.
test("the post page says creator metadata is seen by its creator alone", () => {
  const step = guideSteps("post_view", { searchable: true, offer: false }).find((s) => s.target === "viewas");
  assert.ok(step, "no step about creator metadata");
  assert.match(step.lines.join(" "), /Only the creator sees it, signed in\. Nobody else does, staff included\./);
  assert.match(step.lines.join(" "), /View as others/);
  assert.equal(TARGETS.viewas, "[data-act='view-as']");
});
