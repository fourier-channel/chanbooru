// The post card's actions on the gallery and every post strip (coordinator
// #1143/#1146; Developer 2026-12-12): resonance and the two votes, drawn by
// ModulationPostCardComponent from what core decided (PostCards#card_acts).
//
// A click writes through the booru's own endpoints -- the favourites and the
// post votes, the same ones the post page uses -- then re-reads the post
// rather than guessing: a favourite also upvotes, and rate limits and locks
// can refuse. The card then shows what the server says, the score only once
// you voted and the resonance count only once you resonate.
//
// Modulation only, one listener on the document, so cards the gallery
// window places later act too.
import { cardWrite, cardState, cardReadUrl } from "./post_card_actions_model";

const REFUSED_MS = 2600;

function csrfToken() {
  const el = document.querySelector('meta[name="csrf-token"]');
  return el ? el.getAttribute("content") : "";
}

function setCount(button, selector, cls, value) {
  let node = button.querySelector(selector);
  if (value === null) {
    if (node) { node.remove(); }
    return;
  }
  if (!node) {
    node = document.createElement("span");
    node.className = cls;
    button.append(node);
  }
  node.textContent = String(value);
}

function draw(acts, state) {
  acts.classList.toggle("is-resonating", state.resonating);
  acts.classList.toggle("is-voted", state.vote !== null);
  if (state.voteId) { acts.dataset.voteId = state.voteId; } else { delete acts.dataset.voteId; }

  const resonance = acts.querySelector('[data-act="resonance"]');
  if (resonance) {
    resonance.setAttribute("aria-pressed", String(state.resonating));
    setCount(resonance, ".modgal-act-count", "modgal-act-count", state.favCount);
  }
  acts.querySelectorAll('[data-act="vote"]').forEach((button) => {
    button.setAttribute("aria-pressed", String(button.dataset.dir === state.vote));
  });

  const votes = acts.querySelector(".modgal-votes");
  const up = votes && votes.querySelector('[data-dir="up"]');
  let score = votes && votes.querySelector(".modgal-score");
  if (!votes) { return; }
  if (state.score === null) {
    if (score) { score.remove(); }
    return;
  }
  if (!score) {
    score = document.createElement("span");
    score.className = "modgal-score";
    score.title = "score";
    up.after(score);
  }
  score.textContent = String(state.score);
}

function refuse(button, why) {
  const title = button.title;
  button.title = why;
  button.classList.add("is-refused");
  setTimeout(() => { button.title = title; button.classList.remove("is-refused"); }, REFUSED_MS);
}

function act(button) {
  const acts = button.closest(".modgal-acts");
  if (!acts || acts.getAttribute("aria-busy") === "true") { return; }
  const postId = acts.dataset.postId;
  const write = cardWrite({
    act: button.dataset.act,
    dir: button.dataset.dir,
    pressed: button.getAttribute("aria-pressed") === "true",
    postId,
    voteId: acts.dataset.voteId,
  });
  if (!write) { return; }

  acts.setAttribute("aria-busy", "true");
  fetch(write.url, {
    method: write.method,
    headers: { "X-CSRF-Token": csrfToken(), Accept: "application/json" },
    credentials: "same-origin",
  })
    .then((response) => {
      if (!response.ok) { refuse(button, `refused (HTTP ${response.status})`); }
      return fetch(cardReadUrl(postId), { headers: { Accept: "application/json" }, credentials: "same-origin" });
    })
    .then((response) => (response.ok ? response.json() : Promise.reject(new Error(`HTTP ${response.status}`))))
    .then((payload) => draw(acts, cardState(payload)))
    .catch((why) => {
      refuse(button, "network error");
      console.error(`post card #${postId}: the action or its re-read failed (${why && why.message ? why.message : why}) -- reload the page to see where it stands`);
    })
    .finally(() => acts.removeAttribute("aria-busy"));
}

$(() => {
  if (document.body.dataset.preset !== "modulation") { return; }
  document.addEventListener("click", (event) => {
    const button = event.target.closest(".modgal-acts .modgal-act");
    if (!button) { return; }
    event.preventDefault();
    act(button);
  });
});

export default { cardWrite, cardState };
