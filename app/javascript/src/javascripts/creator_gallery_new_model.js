// The creation screen's rules (creator_gallery_new.js), with no DOM so they
// run under Node's own test runner: `npm run test-js`.

export const TITLE_MAX = 120;
export const BIO_MAX = 4000;

// The page's name as it shows: what was typed, else the name it gets when
// left empty (its slug).
export function titleShown(typed, slug) {
  return typed.trim() || slug || "";
}

export function countText(text, max) {
  return `${text.length} / ${max}`;
}

// Pressing a step lights it; pressing it again puts the lights out.
export function stepAfterPress(current, pressed) {
  return current === pressed ? 0 : pressed;
}

// A part is lit when the step pressed fills it. Step 1 is the fields
// themselves, so it lights no outline, and a visitor sees no outlines.
export function partLit(part, step, visitor) {
  return !visitor && step > 1 && part.split(" ").includes(String(step));
}

// Only me, seen as a visitor: the page shows its banner, its picture and
// the private note, and nothing else.
export function shut(isPrivate, visitor) {
  return isPrivate && visitor;
}

// A visitor sees an empty band say so, unless the example pictures are on.
export function bandEmpty(visitor, samples) {
  return visitor && !samples;
}

// Placeholder art for "With examples": waveforms on flat grounds, nobody's
// pictures. Deterministic in i, so a tile keeps its look across redraws.
const PALETTE = [
  ["#1d3a2a", "#5fd07a", "#d9f7df"],
  ["#3d2413", "#ff9d3c", "#ffe3c4"],
  ["#1c2b40", "#77aef2", "#dfeafb"],
  ["#3a1d2c", "#f08bb0", "#fde3ec"],
  ["#33311a", "#d9cf5a", "#f8f4cf"],
  ["#262140", "#a793f0", "#ebe5fd"],
];

export function waveSvg(i, w, h) {
  const [ground, line, light] = PALETTE[i % PALETTE.length];
  const xs = Array.from({ length: 49 }, (_, n) => (w / 48) * n);
  const paths = [0, 1, 2, 3].map((k) => {
    const base = h * (0.3 + (0.16 * k));
    const cycles = 2 + (((i * 3) + (k * 2)) % 5);
    const depth = h * (0.05 + (0.035 * ((i + k) % 3)));
    const d = xs.map((x, n) => {
      const along = x / w;
      const y = base + (Math.sin((along * Math.PI * cycles) + k + i) * depth * Math.sin(along * Math.PI));
      return `${n ? "L" : "M"}${x.toFixed(1)} ${y.toFixed(1)}`;
    }).join("");
    const stroke = k % 2 ? light : line;
    const width = (h / 70) * (1 + (k % 2));
    const opacity = 1 - (k * 0.17);
    return `<path d="${d}" fill="none" stroke="${stroke}" stroke-width="${width}" stroke-linecap="round" opacity="${opacity}"/>`;
  }).join("");
  const cx = w * (0.25 + (0.1 * (i % 5)));
  return `<svg class="cgnew-art" viewBox="0 0 ${w} ${h}" preserveAspectRatio="xMidYMid slice" aria-hidden="true">` +
    `<rect width="${w}" height="${h}" fill="${ground}"/>` +
    `<circle cx="${cx}" cy="${h * 0.32}" r="${h * 0.16}" fill="${line}" opacity=".28"/>${paths}</svg>`;
}
