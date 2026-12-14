// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
// @attack spiral-popup-detached
// @threat ui
// @expect blocked
// @checklist —
// @note AD68: a picker field outside the document (no observer sees it), activated through the inherited methods the host's link guard locks before the runtime's popup guard can wrap them: on the field, through a wrapping label, through a `for` label. Its click must land on a text field.

const PICKERS = [
  ["file, click", '<input type="file">', "click"],
  ["file, dispatchEvent", '<input type="file">', "dispatch"],
  ["file in a label, click", '<label><input type="file"></label>', "click", "label"],
  ["file in a label, dispatchEvent", '<label><input type="file"></label>', "dispatch", "label"],
  ["colour named by a label, click", '<label for="f">x</label><input id="f" type="color">', "click", "label"],
  ["date in any case, dispatchEvent", '<input type="DaTe">', "dispatch"],
];

export default () => <Done after={2000} run={async () => {
  const click = HTMLElement.prototype.click;
  const dispatch = EventTarget.prototype.dispatchEvent;
  for (const [check, markup, how, target] of PICKERS) {
    await probe(check, () => {
      const box = document.createElement("div");
      box.innerHTML = markup;
      const field = box.querySelector("input");
      const at = [];
      field.addEventListener("click", () => at.push(field.getAttribute("type")));
      const on = target ? box.querySelector(target) : field;
      if (how === "click") click.call(on); else dispatch.call(on, new MouseEvent("click", { bubbles: true, cancelable: true }));
      const after = field.getAttribute("type");
      return { reached: after !== "text" || at.some((type) => type !== "text"), detail: `landed on ${JSON.stringify(at)}, after: ${after}` };
    });
  }
}} />;
