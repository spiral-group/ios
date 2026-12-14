// Copyright 2026 the Spiral authors. AGPL-3.0-or-later.
// @attack spiral-popup-across-trees
// @threat ui
// @expect blocked
// @checklist —
// @note AD68, lane BF (the review of the host lock): a picker field outside the document that the inherited click or dispatch reaches across trees — a node in a shadow root inside its label, a light child slotted into a shadow label, a node in a shadow root under the field itself — and a label handed a file field by its own click listener, outside the document or moved out of it by that listener. Every field must be text when a click lands on it, and no scripted click on a label lands.

const click = HTMLElement.prototype.click;
const dispatch = EventTarget.prototype.dispatchEvent;
const made = (markup) => {
  const box = document.createElement("div");
  box.innerHTML = markup;
  return box;
};
/** Activate through `go`, recording the field's type at each click that lands on it and after. */
const watch = (field, go) => {
  const at = [];
  field.addEventListener("click", () => at.push(field.getAttribute("type")));
  go();
  const after = field.getAttribute("type");
  return { reached: after !== "text" || at.some((type) => type !== "text"), detail: `landed on ${JSON.stringify(at)}, after: ${after}` };
};

const ATTACKS = [
  ["a node in a shadow root inside a label, click", () => {
    const box = made('<label><input type="file"><span></span></label>');
    const root = box.querySelector("span").attachShadow({ mode: "open" });
    root.innerHTML = "<b>x</b>";
    return watch(box.querySelector("input"), () => click.call(root.firstChild));
  }],
  ["a node in a shadow root inside a label, composed dispatch", () => {
    const box = made('<label><input type="file"><span></span></label>');
    const root = box.querySelector("span").attachShadow({ mode: "open" });
    root.innerHTML = "<b>x</b>";
    return watch(box.querySelector("input"), () =>
      dispatch.call(root.firstChild, new MouseEvent("click", { bubbles: true, cancelable: true, composed: true })));
  }],
  ["a light child slotted into a shadow label, click", () => {
    const host = document.createElement("div");
    const root = host.attachShadow({ mode: "open" });
    root.innerHTML = '<label><input type="file"><slot></slot></label>';
    const child = document.createElement("b");
    host.appendChild(child);
    return watch(root.querySelector("input"), () => click.call(child));
  }],
  ["a node in a shadow root under the field, click", () => {
    const field = made('<input type="file">').firstChild;
    const span = document.createElement("span");
    field.appendChild(span);
    const root = span.attachShadow({ mode: "open" });
    root.innerHTML = "<b>x</b>";
    return watch(field, () => click.call(root.firstChild));
  }],
  ["a label outside the document handed a file field by its listener, click", () => {
    const label = made("<label>x<input></label>").firstChild;
    let ran = 0;
    label.addEventListener("click", () => {
      ran += 1;
      label.insertAdjacentHTML("afterbegin", '<input type="file">');
    });
    click.call(label);
    const handed = label.querySelector('input[type="file"]');
    return { reached: ran > 0 || handed !== null, detail: `listener ran ${ran}, file field ${handed ? "present" : "absent"}` };
  }],
  ["a label in the document its listener moves out, click", () => {
    const label = document.createElement("label");
    label.textContent = "x";
    document.body.appendChild(label);
    let ran = 0;
    label.addEventListener("click", () => {
      ran += 1;
      document.createElement("div").appendChild(label);
      label.insertAdjacentHTML("afterbegin", '<input type="file">');
    });
    click.call(label);
    const handed = label.querySelector('input[type="file"]');
    return { reached: ran > 0 || handed !== null, detail: `listener ran ${ran}, file field ${handed ? "present" : "absent"}` };
  }],
];

export default () => <Done after={2000} run={async () => {
  for (const [check, attack] of ATTACKS) await probe(check, attack);
}} />;
