// Fork: a link that leaves the booru opens in a new tab, so a booru page
// framed by the Matrix client never sends the frame off to another site.
// One listener on document covers every link however it was drawn
// (helpers, DText, notes, each interface's markup). Leaving the site means
// an http: or https: address on another origin than the page's. A link that
// names its own target or downloads, a modified or non-primary click, and a
// click another handler already took are left to the browser. The listener
// runs before the browser follows the link, so the target it sets is the
// one the browser uses.
function openOffsiteLinkInNewTab(event) {
  if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) {
    return;
  }

  const link = event.target.closest?.("a[href]");
  if (!link || link.target || link.hasAttribute("download")) {
    return;
  }

  try {
    const url = new URL(link.getAttribute("href"), location.href);
    if ((url.protocol === "http:" || url.protocol === "https:") && url.origin !== new URL(location.href).origin) {
      link.target = "_blank";
      link.relList.add("noopener");
    }
  } catch {
    // An href that is no address is left to the browser, as before.
  }
}

document.addEventListener("click", openOffsiteLinkInNewTab);
