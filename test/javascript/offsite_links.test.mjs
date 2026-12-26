// Links that leave the booru open in a new tab (offsite_links.js), so a
// booru page framed by the Matrix client never sends the frame off to
// another site. One click listener on document covers every link however
// it was drawn: helpers, DText, notes and each interface's own markup.
// "Leaves the site" means an http: or https: address on another origin than
// the page's. Run by `npm run test-js`.
//
// The module installs its listener on document at load, so this hands it a
// document that records the listener and drives the REAL module through it.
import { test } from "node:test";
import assert from "node:assert/strict";

const listeners = {};
globalThis.document = { addEventListener(type, fn) { listeners[type] = fn; } };
globalThis.location = { href: "https://booru.example.test/posts/1" };

await import("../../app/javascript/src/javascripts/offsite_links.js");

class Link {
  constructor(href, attrs = {}) {
    this.attrs = { href, ...attrs };
    this.target = attrs.target || "";
    this.rels = new Set((attrs.rel || "").split(/\s+/).filter(Boolean));
    this.relList = { add: (r) => this.rels.add(r) };
  }
  getAttribute(name) { return this.attrs[name] ?? null; }
  hasAttribute(name) { return name in this.attrs; }
  closest(selector) { return selector === "a[href]" && this.attrs.href !== undefined ? this : null; }
}

function click(link, over = {}) {
  const event = { target: { closest: (s) => link.closest(s) }, button: 0, defaultPrevented: false, metaKey: false, ctrlKey: false, shiftKey: false, altKey: false, ...over };
  listeners.click(event);
  return link;
}

test("listens for clicks on document", () => {
  assert.equal(typeof listeners.click, "function");
});

test("a link to another site opens in a new tab, with no opener", () => {
  for (const h of ["https://example.com/a", "http://example.com/", "//example.com/x", "https://booru.example.test:8443/", "http://booru.example.test/posts/1", "https://media.booru.example.test/a.jpg"]) {
    const link = click(new Link(h, { rel: "external noreferrer nofollow" }));
    assert.equal(link.target, "_blank", h);
    assert.ok(link.rels.has("noopener"), h);
    assert.ok(link.rels.has("nofollow"), h);
  }
});

test("a link on this site, or not to a web address, is left alone", () => {
  for (const h of ["/posts?tags=a", "../wiki_pages/a", "#comments", "https://booru.example.test/artists/1", "?page=2", "javascript:void(0)", "mailto:a@example.com", "http://["]) {
    const link = click(new Link(h));
    assert.equal(link.target, "", h);
    assert.ok(!link.rels.has("noopener"), h);
  }
});

test("a link that already names its target, or downloads, keeps its own way", () => {
  assert.equal(click(new Link("https://example.com/", { target: "_self" })).target, "_self");
  const download = click(new Link("https://example.com/a.jpg", { download: "" }));
  assert.equal(download.target, "");
});

test("a modified click, another button or a click a handler took is left to the browser", () => {
  for (const over of [{ metaKey: true }, { ctrlKey: true }, { shiftKey: true }, { altKey: true }, { button: 1 }, { defaultPrevented: true }]) {
    const link = click(new Link("https://example.com/"), over);
    assert.equal(link.target, "", JSON.stringify(over));
  }
});

test("a click outside any link does nothing", () => {
  assert.doesNotThrow(() => listeners.click({ target: { closest: () => null }, button: 0 }));
  assert.doesNotThrow(() => listeners.click({ target: {}, button: 0 }));
});
