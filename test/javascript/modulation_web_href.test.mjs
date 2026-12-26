// The post view writes a payload's href into the page only through webHref
// (modulation_payloads.js): an address that resolves to http: or https: is
// kept, a path on this site resolves to the page's own scheme and is kept,
// and anything else -- javascript:, data:, vbscript:, mxc:, a string that is
// no address at all -- is refused, so the field is drawn as text.
import { test } from "node:test";
import assert from "node:assert/strict";
import { webHref } from "../../app/interfaces/modulation/javascript/modulation_payloads.js";

const page = "https://booru.example.test/posts/1";

test("keeps a web address and a path on this site", () => {
  for (const h of ["https://example.com/a.jpg", "http://example.com/", "/posts?tags=a", "../wiki_pages/a", "#comments", "HTTPS://EXAMPLE.COM/"]) {
    assert.equal(webHref(h, page), h, h);
  }
});

test("refuses every other scheme and anything that is not an address", () => {
  for (const h of ["javascript:alert(1)", " JavaScript:alert(1)", "java\tscript:alert(1)", "data:text/html,x", "vbscript:x", "mxc://41chan.net/abc", "blob:https://booru.example.test/x", "http://[", "", null, undefined, 5]) {
    assert.equal(webHref(h, page), null, String(h));
  }
});
