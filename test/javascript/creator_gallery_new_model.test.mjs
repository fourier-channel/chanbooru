// The creation screen's rules (creator_gallery_new_model.js; #4423). No DOM,
// so it runs under Node's own test runner: `npm run test-js`.
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  titleShown, countText, stepAfterPress, partLit, shut, bandEmpty, waveSvg, TITLE_MAX,
} from "../../app/javascript/src/javascripts/creator_gallery_new_model.js";

test("the name shown is what was typed, else the slug", () => {
  assert.equal(titleShown("  Juniper's place ", "juniper"), "Juniper's place");
  assert.equal(titleShown("   ", "juniper"), "juniper");
  assert.equal(titleShown("", null), "");
});

test("a counter counts what was typed, spaces included", () => {
  assert.equal(countText("ab ", TITLE_MAX), "3 / 120");
});

test("a step pressed twice puts its lights out", () => {
  assert.equal(stepAfterPress(0, 3), 3);
  assert.equal(stepAfterPress(3, 4), 4);
  assert.equal(stepAfterPress(4, 4), 0);
});

test("a part is lit by the steps it names, never by step 1, never for a visitor", () => {
  assert.equal(partLit("3 4", 3, false), true);
  assert.equal(partLit("3 4", 4, false), true);
  assert.equal(partLit("4", 3, false), false);
  assert.equal(partLit("3 4", 1, false), false);
  assert.equal(partLit("3 4", 3, true), false);
  // "34" is no step: the parts are whole numbers.
  assert.equal(partLit("34", 3, false), false);
});

test("only Only me seen as a visitor is shut", () => {
  assert.equal(shut(true, true), true);
  assert.equal(shut(true, false), false);
  assert.equal(shut(false, true), false);
});

test("a visitor's band is empty until the examples are on", () => {
  assert.equal(bandEmpty(true, false), true);
  assert.equal(bandEmpty(true, true), false);
  assert.equal(bandEmpty(false, false), false);
});

test("the placeholder art is the same picture for the same tile, and differs between tiles", () => {
  assert.equal(waveSvg(2, 200, 250), waveSvg(2, 200, 250));
  assert.notEqual(waveSvg(2, 200, 250), waveSvg(3, 200, 250));
  assert.match(waveSvg(0, 1400, 300), /^<svg class="cgnew-art" viewBox="0 0 1400 300"/);
  assert.equal((waveSvg(1, 200, 250).match(/<path /g) || []).length, 4);
  assert.doesNotMatch(waveSvg(5, 200, 250), /NaN|undefined/);
});
