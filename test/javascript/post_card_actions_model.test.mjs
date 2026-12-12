// The post card's actions (post_card_actions_model.js): which write a click
// makes and what the card shows after the server reads the post back. Held to
// the Developer's answers (2026-12-12, #1259): resonance is the booru's
// favourite, and the score and the resonance count show only once you acted.
import { test } from "node:test";
import assert from "node:assert/strict";
import { cardWrite, cardState, cardReadUrl, jailWrite, JAIL_ARM_MS } from "../../app/interfaces/modulation/javascript/post_card_actions_model.js";

test("resonance writes through the booru's own favourites", () => {
  assert.deepEqual(cardWrite({ act: "resonance", pressed: false, postId: "12" }), { method: "POST", url: "/favorites?post_id=12" });
  assert.deepEqual(cardWrite({ act: "resonance", pressed: true, postId: "12" }), { method: "DELETE", url: "/favorites/12" });
});

test("a vote casts, switches or takes back through the booru's own votes", () => {
  assert.deepEqual(cardWrite({ act: "vote", dir: "up", pressed: false, postId: "12" }), { method: "POST", url: "/posts/12/votes?score=1" });
  assert.deepEqual(cardWrite({ act: "vote", dir: "down", pressed: false, postId: "12", voteId: "5" }), { method: "POST", url: "/posts/12/votes?score=-1" });
  assert.deepEqual(cardWrite({ act: "vote", dir: "up", pressed: true, postId: "12", voteId: "5" }), { method: "DELETE", url: "/post_votes/5" });
});

test("a click it cannot place writes nothing", () => {
  assert.equal(cardWrite({ act: "vote", dir: "up", pressed: true, postId: "12" }), null, "no vote id to take back");
  assert.equal(cardWrite({ act: "vote", dir: "sideways", pressed: false, postId: "12" }), null);
  assert.equal(cardWrite({ act: "jail", postId: "12" }), null);
});

test("the score shows only once you voted, the count only once you resonate", () => {
  const none = cardState({ score: { total: 9, vote: null, vote_id: null }, fav: { count: 4, faved: false } });
  assert.deepEqual(none, { resonating: false, favCount: null, vote: null, voteId: null, score: null });

  const both = cardState({ score: { total: 10, vote: "up", vote_id: 77 }, fav: { count: 5, faved: true } });
  assert.deepEqual(both, { resonating: true, favCount: 5, vote: "up", voteId: "77", score: 10 });

  const down = cardState({ score: { total: -2, vote: "down", vote_id: 8 }, fav: { count: 0, faved: false } });
  assert.equal(down.score, -2);
  assert.equal(down.favCount, null);
});

test("a payload missing its parts reads as nothing done", () => {
  assert.deepEqual(cardState(null), { resonating: false, favCount: null, vote: null, voteId: null, score: null });
  assert.deepEqual(cardState({ score: { vote: "sideways", total: 3 } }).vote, null);
});

test("the re-read is the post view's payload, read ahead", () => {
  assert.equal(cardReadUrl("12"), "/posts/12/modulation.json?q=&prefetch=1");
});

test("the jail is the post page pill's, naming the grid, armed before it writes", () => {
  assert.deepEqual(jailWrite("12"), { method: "PATCH", url: "/modulation/posts/12/moderation", body: { jail: true, from: "grid" } });
  assert.equal(JAIL_ARM_MS, 4000);
});
