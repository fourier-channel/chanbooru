// Fourier's tour engine, the part with no DOM (fourier_tour_model.js): where
// her box floats beside the part it is about, which lit part a click lands
// on, the holes in the dim, and what the Guide button does next. Held to the
// guide redesign (coordinator #1727): no panel, boxes beside their element,
// on screen at 390 px, highlight mode on the first click and the tour on the
// second.
import { test } from "node:test";
import assert from "node:assert/strict";
import { placeBox, hitTarget, holeRects, nextMode, catchPath, clearSpot, BOX_MARGIN } from "../../app/javascript/src/javascripts/fourier_tour_model.js";

const rect = (left, top, width, height) => ({ left, top, right: left + width, bottom: top + height, width, height });
const desktop = { width: 1280, height: 800 };
const phone = { width: 390, height: 844 };
const box = { width: 360, height: 180 };

const onScreen = (pos, size, view) => pos.left >= BOX_MARGIN && pos.top >= BOX_MARGIN &&
  pos.left + size.width <= view.width - BOX_MARGIN && pos.top + size.height <= view.height - BOX_MARGIN;
const overlaps = (pos, size, r) => pos.left < r.right && pos.left + size.width > r.left && pos.top < r.bottom && pos.top + size.height > r.top;

test("a box with no part to describe sits in the middle of the screen", () => {
  const pos = placeBox(null, box, desktop);
  assert.equal(pos.side, "centre");
  assert.equal(pos.left, (desktop.width - box.width) / 2);
  assert.equal(pos.top, (desktop.height - box.height) / 2);
});

test("the box floats below its part when there is room, aligned with it", () => {
  const target = rect(100, 100, 200, 40);
  const pos = placeBox(target, box, desktop);
  assert.equal(pos.side, "below");
  assert.equal(pos.left, 100);
  assert.ok(pos.top >= target.bottom);
  assert.ok(!overlaps(pos, box, target));
});

test("above when below has no room, then beside", () => {
  assert.equal(placeBox(rect(100, 700, 200, 60), box, desktop).side, "above");
  const tall = rect(40, 20, 300, 760);
  const beside = placeBox(tall, box, desktop);
  assert.equal(beside.side, "right");
  assert.ok(!overlaps(beside, box, tall));
  assert.equal(placeBox(rect(900, 20, 360, 760), box, desktop).side, "left");
});

test("a part that fills the screen gets the box over its foot, never off screen", () => {
  const full = rect(0, 0, 1280, 800);
  const pos = placeBox(full, box, desktop);
  assert.equal(pos.side, "over");
  assert.ok(onScreen(pos, box, desktop));
});

test("every box stays on screen at 390 px, wherever its part is", () => {
  const narrow = { width: phone.width - (2 * BOX_MARGIN), height: 200 };
  [rect(0, 0, 390, 60), rect(300, 400, 90, 40), rect(-50, 820, 500, 100), rect(10, 10, 370, 820), rect(200, -300, 100, 50), null].forEach((target) => {
    const pos = placeBox(target, narrow, phone);
    assert.ok(onScreen(pos, narrow, phone), `off screen for ${JSON.stringify(target)}: ${JSON.stringify(pos)}`);
  });
});

test("a part scrolled out of view still gets a box on screen", () => {
  const pos = placeBox(rect(100, 2000, 200, 40), box, desktop);
  assert.ok(onScreen(pos, box, desktop));
});

test("a click lands on the smallest lit part under it, or none", () => {
  const outer = rect(0, 0, 500, 500);
  const inner = rect(100, 100, 50, 50);
  assert.equal(hitTarget({ x: 120, y: 120 }, [outer, inner]), 1);
  assert.equal(hitTarget({ x: 10, y: 10 }, [outer, inner]), 0);
  assert.equal(hitTarget({ x: 900, y: 10 }, [outer, inner]), -1);
  assert.equal(hitTarget({ x: 10, y: 10 }, [null, outer]), 1, "a part not on the page is skipped");
  assert.equal(hitTarget({ x: 10, y: 10 }, []), -1);
});

test("the holes in the dim are the lit parts, padded and cut to the screen", () => {
  const holes = holeRects([rect(10, 10, 100, 50), rect(-40, -40, 60, 60), rect(0, 900, 50, 50), null], desktop, 4);
  assert.deepEqual(holes[0], { x: 6, y: 6, width: 108, height: 58 });
  assert.deepEqual(holes[1], { x: 0, y: 0, width: 24, height: 24 });
  assert.equal(holes.length, 2, "a part off screen or missing cuts no hole");
});

test("the Guide button lights the parts first, starts the tour second, and leaves third", () => {
  assert.equal(nextMode("idle"), "highlight");
  assert.equal(nextMode("highlight"), "tour");
  assert.equal(nextMode("tour"), "idle");
});

// The layer that takes clicks while she guides is the screen less the holes
// that must still work: the Guide button always, and in a tour the part she
// is on (the dashboard's tour has the viewer tick names and press Send).
test("the click layer is the whole screen less the holes that still work", () => {
  assert.equal(catchPath({ width: 100, height: 50 }, []), "M0 0H100V50H0Z");
  assert.equal(catchPath({ width: 100, height: 50 }, [{ x: 10, y: 5, width: 20, height: 8 }]), "M0 0H100V50H0Z M10 5h20v8h-20Z");
});

// Her overview in highlight mode belongs to no part, so it sits where it
// hides the least of what is lit, and never the Guide button: at 390 px a
// corner box covered the post page's actions, tags and wheel switch.
test("the overview box sits where it hides the least of what is lit", () => {
  const narrow = { width: 374, height: 253 };
  const post = [rect(0, 172, 390, 430), rect(300, 565, 60, 30), rect(0, 618, 390, 73), rect(0, 707, 390, 125)];
  const guide = rect(300, 40, 70, 30);
  const spot = clearSpot(narrow, phone, post, [guide]);
  assert.ok(onScreen(spot, narrow, phone));
  assert.ok(!overlaps(spot, narrow, guide), "the overview covers the Guide button");
  const hidden = (s) => post.filter((r) => overlaps(s, narrow, r)).length;
  assert.ok(hidden(spot) <= 1, `hides ${hidden(spot)} lit parts at ${JSON.stringify(spot)}`);

  const wide = clearSpot(box, desktop, [rect(800, 500, 480, 300)], []);
  assert.ok(!overlaps(wide, box, rect(800, 500, 480, 300)), "a free corner exists on a desktop");
});
