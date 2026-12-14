// Fourier's tours, the part with no DOM (fourier_tour.js draws them), so
// test/javascript runs it under Node.
//
// Her timing, the sign-in pages' own (MAS components/fourier.html): the first
// bubble after 300ms, then long enough to read each before the next.
export const FIRST_BUBBLE_MS = 300;
export const bubbleWait = (text) => Math.min(1800, 450 + (16 * text.length));

// Her box floats beside the part of the page it is about (coordinator #1727):
// below it when there is room, else above, else to its right or left, else
// over its foot. It never leaves the screen: BOX_MARGIN from every edge, so
// it stays whole at 390 px.
export const BOX_MARGIN = 8;
export const BOX_GAP = 12;

const clamp = (value, low, high) => Math.min(Math.max(value, low), Math.max(low, high));

// @param target [Object, null] the part's client rect (left, top, right,
//   bottom), null for a step about no part
// @param box [Object] the box's width and height
// @param view [Object] the screen's width and height
// @return [Object] { side, left, top }, side one of centre, below, above,
//   right, left, over
export function placeBox(target, box, view) {
  const maxLeft = view.width - BOX_MARGIN - box.width;
  const maxTop = view.height - BOX_MARGIN - box.height;
  if (!target) {
    return { side: "centre", left: clamp((view.width - box.width) / 2, BOX_MARGIN, maxLeft), top: clamp((view.height - box.height) / 2, BOX_MARGIN, maxTop) };
  }
  const fitsTop = (top) => top >= BOX_MARGIN && top <= maxTop;
  const fitsLeft = (left) => left >= BOX_MARGIN && left <= maxLeft;
  const alongX = clamp(target.left, BOX_MARGIN, maxLeft);
  const alongY = clamp(target.top, BOX_MARGIN, maxTop);
  const below = target.bottom + BOX_GAP;
  const above = target.top - BOX_GAP - box.height;
  const right = target.right + BOX_GAP;
  const left = target.left - BOX_GAP - box.width;
  if (fitsTop(below)) { return { side: "below", left: alongX, top: below }; }
  if (fitsTop(above)) { return { side: "above", left: alongX, top: above }; }
  if (fitsLeft(right)) { return { side: "right", left: right, top: alongY }; }
  if (fitsLeft(left)) { return { side: "left", left, top: alongY }; }
  return { side: "over", left: alongX, top: clamp(maxTop, BOX_MARGIN, maxTop) };
}

// Where a box that belongs to no part sits (her overview in highlight mode):
// of the spots down the screen at its left, middle and right, the one that
// touches the fewest lit parts, then covers the least of them; never one over
// `keep` (the Guide button), which must stay pressable. A corner alone hid the
// post page's actions, tags and wheel switch at 390 px.
export function clearSpot(box, view, lit, keep) {
  const maxLeft = view.width - BOX_MARGIN - box.width;
  const maxTop = view.height - BOX_MARGIN - box.height;
  const xs = [maxLeft, BOX_MARGIN, (view.width - box.width) / 2].map((x) => clamp(x, BOX_MARGIN, maxLeft));
  const ys = [];
  for (let y = maxTop; y > BOX_MARGIN; y -= 16) { ys.push(y); }
  ys.push(BOX_MARGIN);
  const cover = (spot, r) => {
    if (!r) { return 0; }
    const w = Math.min(spot.left + box.width, r.right) - Math.max(spot.left, r.left);
    const h = Math.min(spot.top + box.height, r.bottom) - Math.max(spot.top, r.top);
    return w > 0 && h > 0 ? w * h : 0;
  };
  const score = (spot) => {
    if (keep.some((r) => cover(spot, r) > 0)) { return Infinity; }
    const areas = lit.map((r) => cover(spot, r)).filter((a) => a > 0);
    return (areas.length * 1e9) + areas.reduce((a, b) => a + b, 0);
  };
  return ys.flatMap((top) => xs.map((left) => ({ left, top: clamp(top, BOX_MARGIN, maxTop) })))
    .reduce((best, spot) => (score(spot) < score(best) ? spot : best));
}

// Which lit part a click at `point` lands on: the smallest one under it, so a
// part inside another is reachable. -1 for none. A null rect is a part not on
// the page.
export function hitTarget(point, rects) {
  const under = rects
    .map((r, i) => ({ r, i }))
    .filter(({ r }) => r && point.x >= r.left && point.x <= r.right && point.y >= r.top && point.y <= r.bottom);
  if (!under.length) { return -1; }
  const area = ({ r }) => (r.right - r.left) * (r.bottom - r.top);
  return under.reduce((best, hit) => (area(hit) < area(best) ? hit : best)).i;
}

// The holes cut in the dim: each lit part, `pad` larger all round, cut to the
// screen. A part off screen or missing cuts none.
export function holeRects(rects, view, pad) {
  return rects.filter(Boolean).map((r) => {
    const x = Math.max(0, r.left - pad);
    const y = Math.max(0, r.top - pad);
    return { x, y, width: Math.min(view.width, r.right + pad) - x, height: Math.min(view.height, r.bottom + pad) - y };
  }).filter((h) => h.width > 0 && h.height > 0);
}

// The layer that takes clicks while she guides, as a CSS clip-path path
// (evenodd): the whole screen, less `holes`, which the page under them keeps.
export function catchPath(view, holes) {
  return [`M0 0H${view.width}V${view.height}H0Z`, ...holes.map((h) => `M${h.x} ${h.y}h${h.width}v${h.height}h-${h.width}Z`)].join(" ");
}

// What the Guide button does next (coordinator #1727): the first press lights
// every part the guide covers, the second starts the tour, a third leaves.
export function nextMode(mode) {
  return { idle: "highlight", highlight: "tour" }[mode] || "idle";
}
