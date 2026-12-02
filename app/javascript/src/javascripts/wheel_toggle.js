// THE WHEEL TOGGLE, ONE DEFINITION for every surface where the mouse wheel
// moves a strip or a panel (Developer, 2026-12-02): the hero band's control
// (operator, 2026-11-01) on the landing band, a creator gallery's band, the
// posts grid and the post stage. Its markup is modulation/_wheel_toggle
// .html.erb and its look modulation/_wheel_toggle.scss; this is its state.
//
// One setting, the viewer's ModulationSetting.wheel_scroll, so the wheel is
// the strip's everywhere or nowhere: a viewer who turned it on over the band
// does not find the grid still giving the wheel to the page. Off by default;
// on until switched off.
//
// Each surface arms its own listener when the toggle is on and removes it
// when off -- never a listener that returns early, because a non-passive
// wheel listener makes the browser wait on the main thread before every
// scroll over it. Hung on window as well for the post view's inline script.
import Notice from "./notice";

// Draw the switch: checked, and a title naming what a press will do.
export function setWheelToggle(btn, on) {
  if (!btn) { return; }
  btn.setAttribute("aria-checked", String(on));
  btn.title = on ? "Mouse wheel: scroll the page" : `Mouse wheel: scroll ${btn.dataset.wheelTarget || "this panel"}`;
}

// Remember the choice server-side, through the endpoint every Modulation view
// choice uses. The page keeps the choice either way; a failed save says it
// will not survive a reload.
export function saveWheelSetting(on) {
  return fetch("/modulation/settings", {
    method: "PATCH",
    headers: { "X-CSRF-Token": (document.querySelector('meta[name="csrf-token"]') || {}).content || "", "Content-Type": "application/json", Accept: "application/json" },
    credentials: "same-origin",
    body: JSON.stringify({ wheel_scroll: on }),
  }).then((r) => {
    if (!r.ok) { throw new Error(`HTTP ${r.status}`); }
  }).catch(() => {
    Notice.error("Could not save the wheel scroll setting; it will not be remembered. Reload the page and set it again.");
  });
}

// Flip one surface's toggle: draw it, arm or disarm through the callbacks,
// save. Returns the new state.
export function flipWheelToggle(btn, { arm, disarm }) {
  const on = btn.getAttribute("aria-checked") !== "true";
  setWheelToggle(btn, on);
  if (on) { arm(); } else { disarm(); }
  saveWheelSetting(on);
  return on;
}

window.FourierWheelToggle = { setWheelToggle, saveWheelSetting, flipWheelToggle };
