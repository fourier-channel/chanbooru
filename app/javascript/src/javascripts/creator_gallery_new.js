// The creation screen's script (creator_galleries/new.html.erb; #4423). The
// page is a plain form without it; it adds:
//
//   - THE STEPS: pressing one lights the parts of the page that step fills,
//     and says in the foot what it does. Step 1 goes to the page name.
//   - VIEW AS A VISITOR: every editing mark goes, and the typed name and bio
//     show as text. Only me, seen as a visitor, shows the private note.
//   - WITH EXAMPLES: placeholder art in the banner, the band and the rows.
//   - ECHOES: the name typed shows in the tab and the rows' heading too,
//     ringed while the name is being typed; counters count; the bio grows.
//
// Rules live in creator_gallery_new_model.js. Nothing here moves the page
// about except what the viewer pressed.
import {
  titleShown, countText, stepAfterPress, partLit, shut, bandEmpty, waveSvg, TITLE_MAX, BIO_MAX,
} from "./creator_gallery_new_model";

const BIO_MIN_HEIGHT = 112;

function initCreatorGalleryNew(root) {
  const state = { step: 0, visitor: false, samples: false };
  const title = root.querySelector(".cgnew-title");
  const bio = root.querySelector(".cgnew-bio");
  const status = root.querySelector("[data-status]");
  const said = (selector) => root.querySelector(selector);
  const isPrivate = () => root.querySelector("input[name='creator_gallery[page_private]'][value='true']").checked;

  const say = (node) => {
    if (node) { status.replaceChildren(...Array.from(node.cloneNode(true).childNodes)); }
  };

  const sayDefault = () => say(said(isPrivate() ? "[data-say='private']" : "[data-say='public']"));

  const drawText = () => {
    const shown = titleShown(title.value, root.dataset.slug);
    root.querySelectorAll("[data-title]").forEach((node) => { node.textContent = shown; });
    said("[data-count='title']").textContent = countText(title.value, TITLE_MAX);
    said("[data-count='bio']").textContent = countText(bio.value, BIO_MAX);
    said("[data-bio-show]").textContent = bio.value.trim() || "Nothing here yet.";
    bio.style.height = "auto";
    bio.style.height = `${Math.max(BIO_MIN_HEIGHT, bio.scrollHeight + 3)}px`;
  };

  const drawArt = () => {
    root.querySelectorAll("[data-wave]").forEach((node) => {
      node.querySelector(".cgnew-art")?.remove();
      if (state.samples) {
        const i = Number(node.dataset.wave);
        const [w, h] = node.classList.contains("cgnew-banner") ? [1400, 300] : [200, 250];
        node.insertAdjacentHTML("afterbegin", waveSvg(i, w, h));
      }
    });
  };

  const draw = () => {
    root.classList.toggle("is-visitor", state.visitor);
    root.classList.toggle("is-samples", state.samples);
    root.querySelectorAll("[data-visitor]").forEach((b) => b.setAttribute("aria-pressed", String(b.dataset.visitor === String(state.visitor))));
    root.querySelectorAll("[data-samples]").forEach((b) => b.setAttribute("aria-pressed", String(b.dataset.samples === String(state.samples))));
    const closed = shut(isPrivate(), state.visitor);
    root.querySelectorAll("[data-unless-shut]").forEach((node) => { node.hidden = closed; });
    root.querySelectorAll("[data-if-shut]").forEach((node) => { node.hidden = !closed; });
    const empty = bandEmpty(state.visitor, state.samples);
    said("[data-headline]").textContent = empty ? "No posts in this band for you yet." : "Your headline goes here";
    root.querySelectorAll("[data-unless-empty]").forEach((node) => { node.hidden = empty; });
    root.querySelectorAll("[data-part]").forEach((node) => {
      node.classList.toggle("is-lit", partLit(node.dataset.part, state.step, state.visitor));
      node.classList.toggle("cgnew-ghost", !state.visitor);
    });
    root.querySelectorAll("[data-step]").forEach((b) => b.setAttribute("aria-pressed", String(Number(b.dataset.step) === state.step)));
    drawArt();
  };

  root.querySelector(".cgnew-steps").addEventListener("click", (event) => {
    const button = event.target.closest("[data-step]");
    if (!button) { return; }
    const n = Number(button.dataset.step);
    state.step = stepAfterPress(state.step, n);
    state.visitor = false;
    draw();
    if (state.step > 1) {
      say(said(`[data-step-say='${n}']`));
    } else {
      sayDefault();
    }
    if (n === 1) { title.focus(); }
  });

  root.querySelectorAll("[data-visitor]").forEach((b) => b.addEventListener("click", () => {
    state.visitor = b.dataset.visitor === "true";
    draw();
  }));
  root.querySelectorAll("[data-samples]").forEach((b) => b.addEventListener("click", () => {
    state.samples = b.dataset.samples === "true";
    draw();
  }));
  root.querySelectorAll("input[name='creator_gallery[page_private]']").forEach((radio) => radio.addEventListener("change", () => {
    draw();
    sayDefault();
  }));

  title.addEventListener("focus", () => root.classList.add("is-on-title"));
  title.addEventListener("blur", () => root.classList.remove("is-on-title"));
  title.addEventListener("input", drawText);
  bio.addEventListener("input", drawText);

  root.classList.add("is-js");
  root.querySelectorAll("[data-js-only]").forEach((node) => { node.hidden = false; });
  drawText();
  draw();
}

$(() => document.querySelectorAll("#creator-gallery-new").forEach(initCreatorGalleryNew));

export default { initCreatorGalleryNew };
