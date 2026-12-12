// The post card's actions without the DOM (post_card_actions.js does the
// clicking): which write a click makes, and what the card shows from the
// post as the server reads it back. Coordinator #1143/#1146; Developer
// 2026-12-12: the score shows only once you voted, the resonance count only
// once you resonate.

// The write a click asks for, or null when it asks for none.
//   act: "resonance" | "vote"; dir: "up" | "down"; pressed: the button's
//   aria-pressed; voteId: the card's data-vote-id.
export function cardWrite({ act, dir, pressed, postId, voteId }) {
  const id = encodeURIComponent(postId);
  if (act === "resonance") {
    return pressed ? { method: "DELETE", url: `/favorites/${id}` } : { method: "POST", url: `/favorites?post_id=${id}` };
  }
  if (act === "vote" && (dir === "up" || dir === "down")) {
    if (pressed) {
      return voteId ? { method: "DELETE", url: `/post_votes/${encodeURIComponent(voteId)}` } : null;
    }
    return { method: "POST", url: `/posts/${id}/votes?score=${dir === "up" ? 1 : -1}` };
  }
  return null;
}

// The card's state from the post view's payload (PostSurface#score_payload
// and #fav_payload): the same reading the post page makes after a vote.
export function cardState(payload) {
  const score = (payload && payload.score) || {};
  const fav = (payload && payload.fav) || {};
  const vote = score.vote === "up" || score.vote === "down" ? score.vote : null;
  const resonating = fav.faved === true;
  return {
    resonating,
    favCount: resonating ? Number(fav.count) || 0 : null,
    vote,
    voteId: vote && score.vote_id !== null && score.vote_id !== undefined ? String(score.vote_id) : null,
    score: vote ? Number(score.total) || 0 : null,
  };
}

// Where the card re-reads its post after a write: the post view's own
// payload, read ahead (no comments, no visit recorded).
export function cardReadUrl(postId) {
  return `/posts/${encodeURIComponent(postId)}/modulation.json?q=&prefetch=1`;
}

// Jail beside Report (Developer 2026-12-12, q-jail-beside-report): the post
// page pill's jail, its reason naming the grid. The first click arms it for
// JAIL_ARM_MS; only a second click inside that time writes.
export const JAIL_ARM_MS = 4000;

export function jailWrite(postId) {
  return {
    method: "PATCH",
    url: `/modulation/posts/${encodeURIComponent(postId)}/moderation`,
    body: { jail: true, from: "grid" },
  };
}
