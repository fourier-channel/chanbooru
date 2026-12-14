// Fourier's guide mode (coordinator #1142; Developer 2026-12-12,
// q-guide-first-visit): a tour of the posts list and of a post's page, drawn
// by the shared fourier_tour.js. This file is the part with no DOM, so
// test/javascript runs it under Node: her steps and lines, which part of the
// page each step is about, when the tour is offered by itself, and what the
// guide button says.
//
// A tour's entry in the viewer's ModulationSetting "tours" is one of:
//   - missing: never seen. Offered once, by itself, starting with her offer
//     (the tour or exploring alone, the viewer's choice);
//   - { at: N }: shown up to step N and closed, or left mid-way. Never
//     offered again by itself; the button resumes at step N;
//   - "done" or "skipped": finished, or declined with "Don't show this
//     again". The button plays it again from the start.
//
// A step: { target, lines, partLines, next, record } as in
// creator_identity_model.js. target is a key of TARGETS (null: none); record
// true on the last step, so finishing it ends the tour "done". partLines is
// what a last step says when picked in highlight mode, without the tour's
// closing words.

// What her box says on entering highlight mode, the Guide button's first
// press (coordinator #1727).
export const GUIDE_OVERVIEW = [
  "Everything I can tell you about on this page is lit up. Pick any of it and I'll explain.",
  "Press Guide again for the whole tour, step by step. Click anywhere else, or press Escape, to leave.",
];

export const GUIDE_TOURS = ["posts_index", "post_view"];

// What each step's target is on the page. A card is the first one the
// viewer can see: the blocklist hides cards in place.
export const TARGETS = {
  search: ".modgal-search",
  signin: ".modgal-signin",
  boards: ".modgal-boards",
  switches: ".modgal-switches",
  facets: ".modgal-tags",
  card: ".modgal-card:not([hidden]):not(.blacklisted-active)",
  panel: ".modgal-panel",
  pager: ".modgal-pager",
  blocklist: "#blocklist-trigger",
  stage: "[data-region='center']",
  actions: "[data-region='actions']",
  tags: "[data-region='tags']",
  wheel: "[data-act='stage-wheel']",
  flanks: "[data-region='stage']",
  viewas: "[data-act='view-as']",
};

const POSTS_OFFER = {
  target: null,
  lines: [
    "Hi, I'm Fourier, the resident signal-processing spirit! This is the posts list: everything on the booru, newest first.",
    "Want a quick tour? About thirty seconds. Close it anytime and I'll keep your place.",
  ],
  next: "Show me",
};

const POSTS_SEARCH = [
  {
    target: "search",
    lines: [
      "Search by tags here. Several tags find the posts that carry all of them.",
      "The sort beside it is remembered, so it stays the way you left it.",
    ],
  },
  {
    target: "boards",
    lines: ["These filter by where a post came from. Press one to narrow to it, and press it again to see everything."],
  },
];

const POSTS_SIGNIN = [
  {
    target: "signin",
    lines: ["Searching and the board filter are for signed-in viewers. Sign in through Manage Session, then Booru: Log In, and both open up."],
  },
];

const POSTS_REST = [
  {
    target: "switches",
    lines: [
      "Two switches. The tag one shows a post's tags when you rest the pointer on its card.",
      "The wheel one steps the posts a row per notch of the mouse wheel.",
    ],
  },
  {
    target: "facets",
    lines: ["In this search lists the tags on these posts, coloured by kind. Unitag shows them in one frame; Grouped sorts them by kind."],
  },
  {
    target: "card",
    lines: ["Each card is one post: its number, and its creator underneath. Press it to open the post."],
  },
  {
    target: "panel",
    lines: ["Only this panel scrolls. Everything above it holds still, so the search is always in reach."],
  },
  {
    target: "pager",
    lines: ["Prev and next page through the results. The a and d keys do the same."],
  },
  {
    target: "blocklist",
    lines: [
      "Last one: your blocklist. Anything it matches is hidden on every page, and the number beside it counts what it hid here.",
      "That's the tour! The Guide button up there plays it again whenever you like.",
    ],
    partLines: ["Your blocklist. Anything it matches is hidden on every page, and the number beside it counts what it hid here."],
    next: "Done",
    record: true,
  },
];

const POST_OFFER = {
  target: null,
  lines: [
    "Hi, I'm Fourier! This is a post's own page.",
    "Want a quick look around? About thirty seconds. Close it anytime and I'll keep your place.",
  ],
  next: "Show me",
};

const POST_STEPS = [
  {
    target: "stage",
    lines: [
      "The picture. Press it to see it bigger.",
      "How big it sits on the page is yours to pick, under More: fit page, fill screen, or natural.",
    ],
  },
  {
    target: "actions",
    lines: ["Vote it up or down, favourite it, open or download the original. More holds the rest."],
  },
  {
    target: "tags",
    lines: [
      "The tags, coloured by kind. The dot on each says where the tag came from.",
      "Borders switches a frame round each pill, if you find them easier to read that way.",
    ],
  },
  {
    target: "viewas",
    lines: [
      "Some posts carry their creator's own metadata: the prompt, and the private tags made from it. Only the creator sees it, signed in. Nobody else does, staff included.",
      "If this post is yours, View as others shows you the page the way everyone else sees it.",
    ],
  },
  {
    target: "wheel",
    lines: ["This switch lets the mouse wheel walk from post to post over the picture. Off, the wheel scrolls the page."],
  },
  {
    target: "flanks",
    lines: [
      "The posts either side of this one peek in at the edges. Press one, or use the left and right arrow keys, to move along.",
      "That's the tour! The Guide button at the top plays it again whenever you like.",
    ],
    partLines: ["The posts either side of this one peek in at the edges. Press one, or use the left and right arrow keys, to move along."],
    next: "Done",
    record: true,
  },
];

const withNext = (list) => list.map((step) => ({ next: "Next", ...step }));

// The steps of a tour. searchable: the page draws the search bar and the
// board filter; without it, the sign-in line stands in their place. The offer is the first step only when the tour was
// offered by itself; the button starts at the first real step.
export function guideSteps(tour, { searchable, offer }) {
  const body = tour === "posts_index"
    ? [...(searchable ? POSTS_SEARCH : POSTS_SIGNIN), ...POSTS_REST]
    : POST_STEPS;
  const opening = tour === "posts_index" ? POSTS_OFFER : POST_OFFER;
  return withNext(offer ? [opening, ...body] : body);
}

// Offered by itself only when never seen.
export function guideToOffer(entry) {
  return entry === null || entry === undefined;
}

// A paused position counts the tour's real steps only, never her offer, so it
// means the same whether the tour was offered or started from the button.
// Shown the offer is shown step 0: offered once, and never by itself again.
export function savedAt(at, offered) {
  return Math.max(0, offered ? at - 1 : at);
}

// Where the button starts the tour: a paused tour at its step, any other at
// the start.
export function resumeAt(entry, total) {
  if (!entry || typeof entry !== "object" || !Number.isInteger(entry.at)) { return 0; }
  return Math.min(Math.max(0, entry.at), total - 1);
}

// The button's words: "Guide", or where a paused tour resumes.
export function guideLabel(entry, total) {
  const at = resumeAt(entry, total);
  return at === 0 ? "Guide" : `Resume the guide (step ${at + 1} of ${total})`;
}
