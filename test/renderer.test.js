"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");

class Element {
  constructor(tag) {
    this.tagName = tag;
    this.children = [];
    this.attributes = Object.create(null);
    this.className = "";
    this.textContent = "";
    this.dataset = Object.create(null);
    this.value = "";
    this.checked = false;
    this.listeners = Object.create(null);
    this.style = {};
    this.classList = { add: name => { this.className += `${this.className ? " " : ""}${name}`; } };
  }
  append(...nodes) { for (const node of nodes) this.appendChild(node); }
  appendChild(node) { this.children.push(node); return node; }
  set textContent(value) { this._textContent = String(value); this.children = []; }
  get textContent() { return this._textContent || ""; }
  setAttribute(key, value) { this.attributes[key] = String(value); }
  removeAttribute(key) { delete this.attributes[key]; }
  addEventListener(name, callback) { this.listeners[name] = callback; }
  input() { this.listeners.input?.(); }
  change() { this.listeners.change?.(); }
  click() { this.listeners.click?.(); }
}

global.window = {};
const createRenderer = require("../src/renderer/a2ui-renderer.js");
global.document = { createElement: tag => new Element(tag) };

function setup(components, dataModel = {}, fireAction = () => {}) {
  const state = { components, dataModel, localModel: {} };
  const root = new Element("main");
  const renderer = createRenderer(state, fireAction);
  renderer.renderTree(root);
  return { state, root, renderer };
}

test("bound Badge updates in place without detaching the rendered element", () => {
  const { root, renderer, state } = setup([
    { id: "root", component: "Column", children: ["badge"] },
    { id: "badge", component: "Badge", label: { "@path": "/status" }, tone: "success" },
  ], { status: "Ready" });
  const badge = root.children[0].children[0];
  assert.equal(badge.textContent, "Ready");
  assert.equal(badge.attributes.role, "status");
  assert.equal(renderer.updateDataModel({ status: "Complete" }), true);
  assert.equal(state.dataModel.status, "Complete");
  assert.equal(root.children[0].children[0], badge);
  assert.equal(badge.textContent, "Complete");
});

test("bound Alert renders text and tone with appropriate ARIA role", () => {
  const { root, renderer } = setup([
    { id: "root", component: "Column", children: ["err", "info"] },
    { id: "err", component: "Alert", text: { "@path": "/msg" }, tone: "error" },
    { id: "info", component: "Alert", text: "Build succeeded", tone: "info" },
  ], { msg: "Build failed" });
  const errAlert = root.children[0].children[0];
  const infoAlert = root.children[0].children[1];
  assert.equal(errAlert.textContent, "Build failed");
  assert.equal(errAlert.attributes.role, "alert");
  assert.equal(errAlert.className, "a2-alert a2-alert-error");
  assert.equal(infoAlert.textContent, "Build succeeded");
  assert.equal(infoAlert.attributes.role, "status");
  assert.equal(infoAlert.className, "a2-alert a2-alert-info");
  // Bound text updates in place.
  assert.equal(renderer.updateDataModel({ msg: "Tests failed" }), true);
  assert.equal(errAlert.textContent, "Tests failed");
});

test("bound Progress handles valid, indeterminate, and out-of-range values in place", () => {
  const { root, renderer } = setup([
    { id: "progress", component: "Progress", label: "Build", value: { "@path": "/percent" } },
  ], { percent: 45 });
  const wrap = root.children[0];
  const bar = wrap.children[1];
  const text = wrap.children[2];
  assert.equal(bar.attributes.value, "45");
  assert.equal(renderer.updateDataModel({ percent: 100 }), true);
  assert.equal(bar.attributes.value, "100");
  assert.equal(text.textContent, "100%");
  assert.equal(renderer.updateDataModel({ percent: null }), true);
  assert.equal(Object.hasOwn(bar.attributes, "value"), false);
  assert.equal(text.textContent, "In progress");
  renderer.updateDataModel({ percent: 140 });
  assert.equal(Object.hasOwn(bar.attributes, "value"), false);
});

test("multiple bound live components update together in place", () => {
  const { renderer, root } = setup([
    { id: "root", component: "Column", children: ["badge", "progress"] },
    { id: "badge", component: "Badge", label: { "@path": "/status" } },
    { id: "progress", component: "Progress", label: "Build", value: { "@path": "/percent" } },
  ], { status: "Ready", percent: 40 });
  assert.equal(renderer.updateDataModel({ status: "Done", percent: 50 }), true);
  assert.equal(root.children[0].children[0].textContent, "Done");
  assert.equal(root.children[0].children[1].children[1].attributes.value, "50");
});

test("component text is assigned as text, not interpreted as HTML", () => {
  const payload = "<img src=x onerror=alert(1)>";
  const { root } = setup([{ id: "text", component: "Text", text: payload }]);
  assert.equal(root.children[0].textContent, payload);
  assert.equal(root.children[0].children.length, 0);
});

test("@path and @local bindings read separate models and react to local changes", () => {
  const { state, root, renderer } = setup([
    { id: "root", component: "Column", children: ["server", "local", "slide"] },
    { id: "server", component: "Text", text: { "@path": "/title" } },
    { id: "local", component: "Text", text: { "@local": "/local/title" } },
    { id: "slide", component: "Text", text: "Slide", visible: { "@local": "/local/showSlide" } },
  ], { title: "Server title", presentation: { showSlide: false } });
  state.localModel.local = { title: "Browser draft", showSlide: false };
  root.children = [];
  renderer.renderTree(root);
  assert.equal(root.children[0].children[0].textContent, "Server title");
  assert.equal(root.children[0].children[1].textContent, "Browser draft");
  assert.equal(root.children[0].children.length, 2);
  state.localModel.local.showSlide = true;
  root.textContent = "";
  renderer.renderTree(root);
  assert.equal(root.children[0].children.length, 3);
  const context = renderer.resolveContext({ server: { "@path": "/title" }, local: { "@local": "/local/title" } });
  assert.equal(context.server, "Server title");
  assert.deepEqual(context.local, { "@local": "/local/title" });
});

test("DataTable renders a semantic, keyboard-focusable table with escaped cells", () => {
  const { root } = setup([
    {
      id: "table",
      component: "DataTable",
      caption: "Query results",
      columns: [
        { key: "name", label: "Name" },
        { key: "count", label: "Count", align: "end" },
      ],
      rows: { "@path": "/results" },
    },
  ], { results: [{ name: "<script>alert(1)</script>", count: 7 }, { name: null }] });

  const region = root.children[0];
  assert.equal(region.attributes.role, "region");
  assert.equal(region.attributes.tabindex, "0");
  assert.equal(region.attributes["aria-label"], "Query results");
  const table = region.children[0];
  assert.equal(table.tagName, "table");
  const [caption, head, body] = table.children;
  assert.equal(caption.tagName, "caption");
  assert.equal(caption.textContent, "Query results");
  assert.equal(head.children[0].children[0].attributes.scope, "col");
  assert.equal(head.children[0].children[1].className, "a2-datatable-align-end");
  assert.equal(body.children[0].children[0].textContent, "<script>alert(1)</script>");
  assert.equal(body.children[0].children[1].textContent, "7");
  assert.equal(body.children[1].children[0].textContent, "—");
  assert.equal(body.children[1].children[1].textContent, "—");
});

test("DataTable uses the empty state for missing or empty rows", () => {
  for (const rows of [undefined, []]) {
    const dataModel = rows === undefined ? {} : { results: rows };
    const { root } = setup([
      {
        id: "table",
        component: "DataTable",
        caption: "Results",
        columns: [{ key: "name", label: "Name" }],
        rows: { "@path": "/results" },
        emptyText: "Nothing found",
      },
    ], dataModel);
    assert.equal(root.children[0].className, "a2-datatable-empty");
    assert.equal(root.children[0].children.at(-1).textContent, "Nothing found");
  }
});

test("nested data bindings resolve escaped JSON pointer tokens", () => {
  const { renderer, root } = setup([
    { id: "root", component: "Column", children: ["text"] },
    { id: "text", component: "Text", text: { "@path": "/a~1b/~0status/0" } },
  ], { "a/b": { "~status": ["Ready"] } });
  assert.equal(root.children[0].children[0].textContent, "Ready");
  assert.equal(renderer.resolveContext({ current: { "@path": "/a~1b/~0status/0" } }).current, "Ready");
});

test("unknown components render a bounded, visible fallback", () => {
  const { root } = setup([{ id: "future", component: "MadeUp" }]);
  assert.equal(root.children[0].textContent, "[unsupported component: MadeUp]");
});

test("TextField and CheckBox edits update local data model values", () => {
  const { state, root } = setup([
    { id: "root", component: "Column", children: ["name", "enabled"] },
    { id: "name", component: "TextField", label: "Name", value: { "@path": "/form/name" } },
    { id: "enabled", component: "CheckBox", label: "Enabled", checked: { "@path": "/form/enabled" } },
  ], { form: { name: "Ada", enabled: false } });

  const field = root.children[0].children[0].children[1];
  const checkbox = root.children[0].children[1].children[0];
  assert.equal(field.value, "Ada");
  assert.equal(root.children[0].children[0].children[0].htmlFor, "a2tf-name");
  assert.equal(field.id, "a2tf-name");
  assert.equal(checkbox.checked, false);
  field.value = "Grace";
  field.listeners.input();
  checkbox.checked = true;
  checkbox.listeners.change();
  assert.equal(state.dataModel.form.name, "Grace");
  assert.equal(state.dataModel.form.enabled, true);
});

test("editable bindings reject root and invalid array paths without partial mutation", () => {
  const { state, root } = setup([
    { id: "root", component: "Column", children: ["root-edit", "array-edit", "array-check"] },
    { id: "root-edit", component: "TextField", label: "Root", value: { "@path": "/" } },
    { id: "array-edit", component: "TextField", label: "Array", value: { "@path": "/items/2/name" } },
    { id: "array-check", component: "CheckBox", label: "Array check", checked: { "@path": "/items/01/ok" } },
  ], { items: [{ name: "existing" }] });

  const row = root.children[0];
  const rootInput = row.children[0].children[1];
  const invalidArrayInput = row.children[1].children[1];
  const invalidCheckbox = row.children[2].children[0];
  rootInput.value = "overwrite";
  invalidArrayInput.value = "overwrite";
  invalidCheckbox.checked = true;
  assert.doesNotThrow(() => rootInput.input());
  assert.doesNotThrow(() => invalidArrayInput.input());
  assert.doesNotThrow(() => invalidCheckbox.change());
  assert.deepEqual(state.dataModel, { items: [{ name: "existing" }] });

  assert.equal(row.children.length, 3);
});

test("editable bindings create missing object paths and update existing canonical array indices", () => {
  const { state, root } = setup([
    { id: "root", component: "Column", children: ["object-edit", "array-edit"] },
    { id: "object-edit", component: "TextField", label: "New", value: { "@path": "/profile/name" } },
    { id: "array-edit", component: "TextField", label: "Item", value: { "@path": "/items/0/name" } },
  ], { items: [{ name: "Before" }] });
  const objectInput = root.children[0].children[0].children[1];
  const arrayInput = root.children[0].children[1].children[1];
  objectInput.value = "Ada";
  arrayInput.value = "After";
  objectInput.input();
  arrayInput.input();
  assert.equal(state.dataModel.profile.name, "Ada");
  assert.equal(state.dataModel.items[0].name, "After");
});

test("TextField and CheckBox have accessible label association and name attributes", () => {
  const { root } = setup([
    { id: "root", component: "Column", children: ["name", "enabled"] },
    { id: "name", component: "TextField", label: "Name", value: { "@path": "/form/name" } },
    { id: "enabled", component: "CheckBox", label: "Enabled", checked: { "@path": "/form/enabled" } },
  ], { form: { name: "", enabled: false } });

  const field = root.children[0].children[0].children[1];
  const fieldLabel = root.children[0].children[0].children[0];
  const checkbox = root.children[0].children[1].children[0];
  const checkboxLabel = root.children[0].children[1].children[1];
  assert.equal(field.name, "a2tf-name");
  assert.equal(fieldLabel.htmlFor, field.id);
  assert.equal(checkbox.name, "a2cb-enabled");
  assert.equal(checkboxLabel.htmlFor, checkbox.id);
});

test("TextField and CheckBox fall back to aria-label when label text is empty", () => {
  const { root } = setup([
    { id: "root", component: "Column", children: ["blank", "empty-cb"] },
    { id: "blank", component: "TextField", label: "", value: { "@path": "/form/name" } },
    { id: "empty-cb", component: "CheckBox", label: "", checked: { "@path": "/form/ok" } },
  ], { form: { name: "", ok: false } });

  const field = root.children[0].children[0].children[1];
  const checkbox = root.children[0].children[1].children[0];
  assert.equal(field.attributes["aria-label"], "blank");
  assert.equal(checkbox.attributes["aria-label"], "empty-cb");
});

test("Button fires current action only; stale button events are ignored after rerender", () => {
  const actions = [];
  const state = {
    components: [{ id: "submit", component: "Button", label: "Save", action: { event: { name: "save" } } }],
    dataModel: {},
  };
  const root = new Element("main");
  const renderer = createRenderer(state, action => actions.push(action));
  renderer.renderTree(root);
  const oldButton = root.children[0];
  oldButton.listeners.click();
  assert.equal(actions.length, 1);
  state.components = [{ id: "submit", component: "Button", label: "Send", action: { event: { name: "send" } } }];
  root.textContent = "";
  root.children = [];
  renderer.renderTree(root);
  oldButton.listeners.click();
  root.children[0].listeners.click();
  assert.equal(actions.length, 2);
  assert.equal(actions[1].action.event.name, "send");
});

test("missing and invalid bound values use safe fallbacks", () => {
  const { root, renderer } = setup([
    { id: "root", component: "Column", children: ["badge", "progress", "text"] },
    { id: "badge", component: "Badge", label: { "@path": "/status" } },
    { id: "progress", component: "Progress", label: "Build", value: { "@path": "/progress" } },
    { id: "text", component: "Text", text: { "@path": "/missing" } },
  ], { status: 3, progress: "25" });
  const children = root.children[0].children;
  assert.equal(children[0].textContent, "—");
  assert.equal(children[1].children[2].textContent, "In progress");
  assert.equal(children[2].textContent, "");
  assert.equal(renderer.pointerGet({ list: ["first"] }, "/list/01"), undefined);
});

test("literal visibility hides entire component subtree and is restored on rerender", () => {
  const { root, renderer, state } = setup([
    { id: "root", component: "Column", children: ["slide1", "slide2"] },
    { id: "slide1", component: "Card", title: "First", visible: true, children: ["one"] },
    { id: "one", component: "Text", text: "Slide one" },
    { id: "slide2", component: "Card", title: "Second", visible: false, children: ["two"] },
    { id: "two", component: "Text", text: "Slide two" },
  ]);
  assert.equal(root.children[0].children.length, 1);
  assert.equal(root.children[0].children[0].children[1].textContent, "Slide one");
  state.components.find(c => c.id === "slide1").visible = false;
  state.components.find(c => c.id === "slide2").visible = true;
  root.children = [];
  renderer.renderTree(root);
  assert.equal(root.children[0].children.length, 1);
  assert.equal(root.children[0].children[0].children[1].textContent, "Slide two");
});

test("local action host callback runs after state change and stale listeners are invalidated", () => {
  const calls = [];
  const state = {
    components: [{ id: "next", component: "Button", label: "Next", action: { local: { operation: "increment", path: "/local/presentation/currentSlide", delta: 1, min: 0, max: 2 } } }],
    dataModel: {},
    localModel: { local: { presentation: { currentSlide: 0 } } },
  };
  const root = new Element("main");
  const renderer = createRenderer(state, () => assert.fail("local action must not fire agent callback"), {
    onLocalChange: info => {
      calls.push(info.state.localModel.local.presentation.currentSlide);
      root.textContent = "";
      renderer.renderTree(root);
    },
  });
  renderer.renderTree(root);
  const staleButton = root.children[0];
  staleButton.click();
  assert.deepEqual(calls, [1]);
  staleButton.click();
  assert.deepEqual(calls, [1]);
  root.children[0].click();
  assert.deepEqual(calls, [1, 2]);
});

test("local setPath and increment buttons update navigation without firing agent actions", () => {
  const agentActions = [];
  const { root, state } = setup([
    { id: "root", component: "Column", children: ["prev", "next"] },
    { id: "prev", component: "Button", label: "Previous", action: { local: { operation: "increment", path: "/local/presentation/currentSlide", delta: -1, min: 0, max: 2 } } },
    { id: "next", component: "Button", label: "Next", action: { local: { operation: "increment", path: "/local/presentation/currentSlide", delta: 1, min: 0, max: 2 } } },
  ], { presentation: { currentSlide: 1 } }, action => agentActions.push(action));
  state.localModel.local = { presentation: { currentSlide: 1 } };
  const previous = root.children[0].children[0];
  const next = root.children[0].children[1];
  previous.click();
  assert.equal(state.localModel.local.presentation.currentSlide, 0);
  root.children[0].children[1].click();
  root.children[0].children[1].click();
  assert.equal(state.localModel.local.presentation.currentSlide, 2);
  assert.equal(agentActions.length, 0);
});

test("local increment honors a single explicit bound", () => {
  const { root, state } = setup([
    { id: "root", component: "Column", children: ["down", "up"] },
    { id: "down", component: "Button", label: "Down", action: { local: { operation: "increment", path: "/local/count", delta: -1, min: 0 } } },
    { id: "up", component: "Button", label: "Up", action: { local: { operation: "increment", path: "/local/count", delta: 1, max: 2 } } },
  ], { count: 0 });
  state.localModel.local = { count: 0 };
  root.children[0].children[0].click();
  assert.equal(state.localModel.local.count, 0);
  root.children[0].children[1].click();
  root.children[0].children[1].click();
  assert.equal(state.localModel.local.count, 2);
});

test("local increment refuses unbounded state and unknown fields", () => {
  const { root, state } = setup([
    { id: "root", component: "Column", children: ["unbounded", "extra"] },
    { id: "unbounded", component: "Button", label: "Unbounded", action: { local: { operation: "increment", path: "/local/count", delta: 1 } } },
    { id: "extra", component: "Button", label: "Extra", action: { local: { operation: "increment", path: "/local/count", delta: 1, min: 0, max: 9, eval: "no" } } },
  ], { count: 0 });
  state.localModel.local = { count: 0 };
  root.children[0].children[0].click();
  assert.equal(state.localModel.local.count, 0);
  root.children[0].children[1].click();
  assert.equal(state.localModel.local.count, 0);
});

test("local setPath accepts bounded scalars and local actions are not agent actions", () => {
  const sent = [];
  const { root, state } = setup([
    { id: "root", component: "Column", children: ["set", "decimal", "unsafe"] },
    { id: "set", component: "Button", label: "Set", action: { local: { operation: "setPath", path: "/local/presentation/currentSlide", value: 3 } } },
    { id: "decimal", component: "Button", label: "Decimal", action: { local: { operation: "setPath", path: "/local/presentation/currentSlide", value: 3.5 } } },
    { id: "unsafe", component: "Button", label: "Bad", action: { local: { operation: "setPath", path: "/local/presentation/currentSlide", value: { html: "<script>" } } } },
  ], { presentation: { currentSlide: 0 } }, action => sent.push(action));
  state.localModel.local = { presentation: { currentSlide: 0 } };
  root.children[0].children[0].click();
  assert.equal(state.localModel.local.presentation.currentSlide, 3);
  root.children[0].children[1].click();
  assert.equal(state.localModel.local.presentation.currentSlide, 3.5);
  root.children[0].children[2].click();
  assert.equal(state.localModel.local.presentation.currentSlide, 3.5);
  assert.equal(sent.length, 0);
});

test("input and append bindings do not permit prototype-pollution pointer segments", () => {
  const { state, root, renderer } = setup([
    { id: "field", component: "TextField", label: "Unsafe", value: { "@local": "/local/__proto__/polluted" } },
  ], {});
  const input = root.children[0].children[1];
  input.value = "attack";
  assert.equal(input.listeners.input, undefined);
  assert.equal({}.polluted, undefined);
  assert.equal(state.localModel.polluted, undefined);
  assert.equal(state.dataModel.polluted, undefined);
  renderer.appendLocalModel("/local/__proto__/polluted", "attack");
  assert.equal({}.polluted, undefined);
  assert.equal(state.localModel.polluted, undefined);
  assert.equal(state.dataModel.polluted, undefined);
  renderer.updateDataModel(JSON.parse('{"__proto__":{"polluted":"attack"}}'));
  assert.equal({}.polluted, undefined);
  assert.equal(state.dataModel.polluted, undefined);
  assert.equal(renderer.pointerGet({ safe: { constructor: "value" } }, "/safe/constructor"), undefined);
  assert.equal(renderer.pointerGet({}, "/safe/construct~1or"), undefined);
  assert.equal(renderer.pointerGet({}, "/safe/~2constructor"), undefined);
});

test("shared host slide sync initializes index, bounds selection, and updates counter", () => {
  const slides = [new Element("article"), new Element("article"), new Element("article")];
  slides.forEach(slide => { slide.classList.toggle = (name, on) => { slide[name] = on; }; });
  const counter = new Element("span");
  const surface = { querySelectorAll: selector => selector === ".a2-slide" ? slides : [] };
  const oldGet = document.getElementById;
  document.getElementById = id => id === "a2ui-slide-counter" ? counter : null;
  const source = require("node:fs").readFileSync(require.resolve("../src/renderer/a2ui-presenter.js"), "utf8");
  const vm = require("node:vm");
  const hostWindow = {};
  const oldBody = document.body;
  document.body = new Element("body");
  document.body.classList.contains = () => false;
  vm.runInNewContext(source, { window: hostWindow, document, requestAnimationFrame: fn => fn() });
  const state = { localModel: { local: { presentation: { currentSlide: 9 } } } };
  hostWindow.syncA2uiSlides(surface, state);
  assert.deepEqual(slides.map(slide => slide.hidden), [true, true, false]);
  assert.equal(counter.textContent, "3 / 3");
  state.localModel.local.presentation.currentSlide = -4;
  hostWindow.syncA2uiSlides(surface, state);
  assert.deepEqual(slides.map(slide => slide.hidden), [false, true, true]);
  assert.equal(counter.textContent, "1 / 3");
  document.getElementById = oldGet;
  document.body = oldBody;
});

test("Button v1.0 renders child component instead of label", () => {
  const { root } = setup([
    { id: "root", component: "Column", children: ["btn"] },
    { id: "btn", component: "Button", child: "btnLabel", variant: "primary",
      action: { event: { name: "click" } } },
    { id: "btnLabel", component: "Text", text: "Submit" },
  ]);
  const btn = root.children[0].children[0];
  assert.equal(btn.tagName, "button");
  assert.equal(btn.className, "a2-button a2-button-primary");
  // The child Text component should be rendered inside the button
  assert.equal(btn.children.length, 1);
  assert.equal(btn.children[0].textContent, "Submit");
});

test("Button v1.0 still supports legacy label property", () => {
  const { root } = setup([
    { id: "btn", component: "Button", label: "Save", action: { event: { name: "save" } } },
  ]);
  assert.equal(root.children[0].textContent, "Save");
});

test("CheckBox v1.0 uses value property instead of checked", () => {
  const { state, root } = setup([
    { id: "root", component: "Column", children: ["cb"] },
    { id: "cb", component: "CheckBox", label: "Enable", value: { "@path": "/form/enabled" } },
  ], { form: { enabled: true } });
  const checkbox = root.children[0].children[0].children[0];
  assert.equal(checkbox.checked, true);
  checkbox.checked = false;
  checkbox.listeners.change();
  assert.equal(state.dataModel.form.enabled, false);
});

test("Text v1.0 variant adds caption CSS class", () => {
  const { root } = setup([
    { id: "t1", component: "Text", text: "Small note", variant: "caption" },
  ]);
  assert.equal(root.children[0].className, "a2-text a2-text-caption");
});

test("TextField v1.0 supports placeholder and variant", () => {
  const { root } = setup([
    { id: "root", component: "Column", children: ["f"] },
    { id: "f", component: "TextField", label: "Bio", value: { "@path": "/bio" },
      placeholder: "Tell us about yourself", variant: "longText" },
  ], { bio: "" });
  const input = root.children[0].children[0].children[1];
  assert.equal(input.tagName, "textarea");
  assert.equal(input.attributes.placeholder, "Tell us about yourself");
});

test("Row v1.0 applies justify and align flex properties", () => {
  const { root } = setup([
    { id: "root", component: "Row", children: ["a"], justify: "center", align: "stretch" },
    { id: "a", component: "Text", text: "A" },
  ]);
  const row = root.children[0];
  assert.equal(row.style.justifyContent, "center");
  assert.equal(row.style.alignItems, "stretch");
});

test("Column v1.0 applies weight flex property", () => {
  const { root } = setup([
    { id: "root", component: "Column", children: ["a"], weight: 2 },
    { id: "a", component: "Text", text: "A" },
  ]);
  const col = root.children[0];
  assert.equal(col.style.flexGrow, "2");
});

test("Image renders with url, alt, and variant class", () => {
  const { root } = setup([
    { id: "root", component: "Column", children: ["img"] },
    { id: "img", component: "Image", url: "https://example.com/a.png", description: "Test", variant: "avatar" },
  ]);
  const img = root.children[0].children[0];
  assert.equal(img.tagName, "img");
  assert.equal(img.src, "https://example.com/a.png");
  assert.equal(img.alt, "Test");
  assert.equal(img.className, "a2-image a2-image-avatar");
});

test("Divider renders hr for horizontal axis", () => {
  const { root } = setup([
    { id: "root", component: "Column", children: ["d"] },
    { id: "d", component: "Divider", axis: "horizontal" },
  ]);
  assert.equal(root.children[0].children[0].tagName, "hr");
});

test("Divider renders div for vertical axis", () => {
  const { root } = setup([
    { id: "root", component: "Column", children: ["d"] },
    { id: "d", component: "Divider", axis: "vertical" },
  ]);
  const div = root.children[0].children[0];
  assert.equal(div.tagName, "div");
  assert.equal(div.className, "a2-divider a2-divider-vertical");
});

test("List renders ul with direction class", () => {
  const { root } = setup([
    { id: "root", component: "Column", children: ["lst"] },
    { id: "lst", component: "List", direction: "horizontal", children: ["a", "b"] },
    { id: "a", component: "Text", text: "A" },
    { id: "b", component: "Text", text: "B" },
  ]);
  const list = root.children[0].children[0];
  assert.equal(list.tagName, "ul");
  assert.equal(list.className, "a2-list a2-list-horizontal");
  assert.equal(list.children.length, 2);
});

test("Tabs renders tab bar and panels with first tab active", () => {
  const { root } = setup([
    { id: "root", component: "Column", children: ["tabs"] },
    { id: "tabs", component: "Tabs", tabs: [
      { label: "A", child: "ta" },
      { label: "B", child: "tb" },
    ] },
    { id: "ta", component: "Text", text: "Content A" },
    { id: "tb", component: "Text", text: "Content B" },
  ]);
  const tabsWrap = root.children[0].children[0];
  assert.equal(tabsWrap.className, "a2-tabs");
  const tabBar = tabsWrap.children[0];
  assert.equal(tabBar.className, "a2-tab-bar");
  assert.equal(tabBar.children.length, 2);
  assert.equal(tabBar.children[0].className, "a2-tab a2-tab-active");
  assert.equal(tabBar.children[1].className, "a2-tab");
  const panels = tabsWrap.children[1];
  assert.equal(panels.children[0].hidden, false);
  assert.equal(panels.children[1].hidden, true);
});

test("ChoicePicker renders options with correct input types", () => {
  const { root } = setup([
    { id: "root", component: "Column", children: ["cp"] },
    { id: "cp", component: "ChoicePicker", variant: "mutuallyExclusive",
      options: [{ value: "a", label: "A" }, { value: "b", label: "B" }],
      value: ["a"] },
  ]);
  const wrap = root.children[0].children[0];
  assert.equal(wrap.className, "a2-choice");
  const group = wrap.querySelector ? wrap.querySelector(".a2-choice-group") : wrap.children[0];
  // Find the inputs in the group
  const items = group.children;
  assert.equal(items[0].children[0].type, "radio");
  assert.equal(items[0].children[0].checked, true);
  assert.equal(items[1].children[0].checked, false);
});

test("Slider renders range input with min/max", () => {
  const { root } = setup([
    { id: "root", component: "Column", children: ["sl"] },
    { id: "sl", component: "Slider", label: "Volume", min: 0, max: 100, value: 50 },
  ]);
  const wrap = root.children[0].children[0];
  assert.equal(wrap.className, "a2-slider");
  const input = wrap.children[1];
  assert.equal(input.type, "range");
  assert.equal(input.min, "0");
  assert.equal(input.max, "100");
  assert.equal(input.value, "50");
});

test("DateTimeInput renders date input with binding", () => {
  const { root } = setup([
    { id: "root", component: "Column", children: ["dt"] },
    { id: "dt", component: "DateTimeInput", label: "Date", value: { "@path": "/date" } },
  ], { date: "2025-06-15" });
  const wrap = root.children[0].children[0];
  assert.equal(wrap.className, "a2-datetime");
  const input = wrap.children[1];
  assert.equal(input.type, "date");
  assert.equal(input.value, "2025-06-15");
});

test("Card v1.0 renders single child via child property", () => {
  const { root } = setup([
    { id: "root", component: "Column", children: ["card"] },
    { id: "card", component: "Card", child: "content" },
    { id: "content", component: "Text", text: "Inside card" },
  ]);
  const card = root.children[0].children[0];
  assert.equal(card.className, "a2-card-box");
  assert.equal(card.children.length, 1);
  assert.equal(card.children[0].textContent, "Inside card");
});

test("Card legacy mode still works with children and title", () => {
  const { root } = setup([
    { id: "root", component: "Column", children: ["card"] },
    { id: "card", component: "Card", title: "My Card", children: ["content"] },
    { id: "content", component: "Text", text: "Inside card" },
  ]);
  const card = root.children[0].children[0];
  assert.equal(card.children[0].className, "a2-card-title");
  assert.equal(card.children[0].textContent, "My Card");
  assert.equal(card.children[1].textContent, "Inside card");
});

test("safeUrl blocks dangerous URL schemes in media components", () => {
  const { root } = setup([
    { id: "root", component: "Column", children: ["img"] },
    { id: "img", component: "Image", url: "javascript:alert(1)" },
  ]);
  const img = root.children[0].children[0];
  assert.equal(img.src, "");

  const { root: root2 } = setup([
    { id: "root", component: "Column", children: ["img2"] },
    { id: "img2", component: "Image", url: "https://example.com/safe.png" },
  ]);
  const img2 = root2.children[0].children[0];
  assert.equal(img2.src, "https://example.com/safe.png");
});

test("List wraps children in li elements for valid HTML", () => {
  const { root } = setup([
    { id: "root", component: "Column", children: ["lst"] },
    { id: "lst", component: "List", children: ["a", "b"] },
    { id: "a", component: "Text", text: "A" },
    { id: "b", component: "Text", text: "B" },
  ]);
  const list = root.children[0].children[0];
  assert.equal(list.tagName, "ul");
  assert.equal(list.children.length, 2);
  assert.equal(list.children[0].tagName, "li");
  assert.equal(list.children[0].className, "a2-list-item");
  assert.equal(list.children[1].tagName, "li");
});

test("Tabs have ARIA tablist semantics", () => {
  const { root } = setup([
    { id: "root", component: "Column", children: ["tabs"] },
    { id: "tabs", component: "Tabs", tabs: [
      { label: "A", child: "ta" },
      { label: "B", child: "tb" },
    ] },
    { id: "ta", component: "Text", text: "A" },
    { id: "tb", component: "Text", text: "B" },
  ]);
  const tabsWrap = root.children[0].children[0];
  const tabBar = tabsWrap.children[0];
  assert.equal(tabBar.attributes.role, "tablist");
  assert.equal(tabBar.children[0].attributes.role, "tab");
  assert.equal(tabBar.children[0].attributes["aria-selected"], "true");
  assert.equal(tabBar.children[1].attributes["aria-selected"], "false");
  const panels = tabsWrap.children[1];
  assert.equal(panels.children[0].attributes.role, "tabpanel");
});

test("Modal has dialog ARIA semantics", () => {
  const { root } = setup([
    { id: "root", component: "Column", children: ["modal"] },
    { id: "modal", component: "Modal", trigger: "btn", content: "panel" },
    { id: "btn", component: "Button", label: "Open", action: { event: { name: "x" } } },
    { id: "panel", component: "Text", text: "Content" },
  ]);
  const modalWrap = root.children[0].children[0];
  const overlay = modalWrap.children[1];
  const content = overlay.children[0];
  assert.equal(content.attributes.role, "dialog");
  assert.equal(content.attributes["aria-modal"], "true");
});

// --- Phase 5 tests ---

test("@call function binding resolves formatString", () => {
  const { root } = setup([
    { id: "root", component: "Text", text: { "@call": "formatString", args: { value: "Hello ${/name}" } } },
  ], { name: "World" });
  assert.equal(root.children[0].textContent, "Hello World");
});

test("@call function binding resolves pluralize", () => {
  const { root } = setup([
    { id: "root", component: "Text", text: { "@call": "pluralize", args: { value: 1, one: "item", other: "items" } } },
  ], { count: 1 });
  assert.equal(root.children[0].textContent, "item");
});

test("@call function binding resolves formatNumber", () => {
  const { root } = setup([
    { id: "root", component: "Text", text: { "@call": "formatNumber", args: { value: 1234.567, decimals: 2 } } },
  ], {});
  assert.equal(root.children[0].textContent, "1234.57");
});

test("template ChildList expands from data model", () => {
  const { root } = setup([
    { id: "root", component: "Column", children: [{ componentId: "item", path: "/items" }] },
    { id: "item", component: "Text", text: "template" },
  ], { items: [{}, {}, {}] });
  const col = root.children[0];
  // Should render 3 child items from the data model list
  assert.equal(col.children.length, 3);
});

test("action.functionCall executes on click without error", () => {
  const { root } = setup([
    { id: "root", component: "Column", children: ["btn"] },
    { id: "btn", component: "Button", child: "lbl", action: { functionCall: { "@call": "openUrl", args: { url: "https://example.com" } } } },
    { id: "lbl", component: "Text", text: "Go" },
  ], {});
  const btn = root.children[0].children[0];
  assert.doesNotThrow(() => btn.click());
});

test("sandboxRpc function call does not throw on click", () => {
  const { root } = setup([
    { id: "root", component: "Column", children: ["btn"] },
    { id: "btn", component: "Button", child: "lbl", action: { functionCall: { "@call": "sandboxRpc", args: { service: "echo", handler: "echo", arguments: { text: "hi" } } } } },
    { id: "lbl", component: "Text", text: "Echo" },
  ], {});
  const btn = root.children[0].children[0];
  // sandboxRpc uses fetch which is not available in Node test env;
  // just verify it doesn't throw.
  assert.doesNotThrow(() => btn.click());
});

test("@checks: TextField renders error element when checks present", () => {
  const state = { components: [
    { id: "root", component: "Column", children: ["tf"] },
    { id: "tf", component: "TextField", label: "Email", value: { "@local": "/local/email" },
      "@checks": [
        { condition: { "@call": "required", args: { value: { "@path": "/local/email" } } }, message: "Email is required" }
      ]
    },
  ], dataModel: {}, localModel: { local: { email: "" } } };
  const renderer = createRenderer(state, () => {});
  const root = new Element("div");
  renderer.renderTree(root);
  const field = root.children[0].children[0];
  // The error element should exist as a child with a2-checks-errors class
  const errorEls = (field.children || []).filter(c => c.className && c.className.includes("a2-checks-errors"));
  assert.ok(errorEls.length > 0, "error element should exist when @checks present");
});

test("@checks: Button blocks action when checks fail", () => {
  let actionFired = false;
  const state = { components: [
    { id: "root", component: "Column", children: ["btn"] },
    { id: "btn", component: "Button", child: "lbl",
      action: { event: { name: "submit" } },
      "@checks": [
        { condition: { "@call": "required", args: { value: { "@path": "/field" } } }, message: "Required" }
      ]
    },
    { id: "lbl", component: "Text", text: "Submit" },
  ], dataModel: { field: "" }, localModel: {} };
  const renderer = createRenderer(state, () => { actionFired = true; });
  const root = new Element("div");
  renderer.renderTree(root);
  // Button with @checks is wrapped in a container div
  const container = root.children[0].children[0];
  assert.equal(container.className, "a2-button-wrap");
  const btn = container.children[0];
  btn.click();
  // Action should NOT fire because /field is empty (required check fails)
  assert.equal(actionFired, false);
  // Error element should be visible with the check message
  const errorEl = container.children[1];
  assert.ok(errorEl.className.includes("a2-checks-errors"), "error element should exist");
  assert.equal(errorEl.style.display !== "none", true, "error should be visible");
  assert.ok(errorEl.textContent.includes("Required"), "should show 'Required' message");
});

test("@checks: Button fires action and clears errors when checks pass", () => {
  let actionFired = false;
  const state = { components: [
    { id: "root", component: "Column", children: ["btn"] },
    { id: "btn", component: "Button", child: "lbl",
      action: { event: { name: "submit" } },
      "@checks": [
        { condition: { "@call": "required", args: { value: { "@path": "/field" } } }, message: "Required" }
      ]
    },
    { id: "lbl", component: "Text", text: "Submit" },
  ], dataModel: { field: "filled" }, localModel: {} };
  const renderer = createRenderer(state, () => { actionFired = true; });
  const root = new Element("div");
  renderer.renderTree(root);
  const container = root.children[0].children[0];
  const btn = container.children[0];
  btn.click();
  // Action SHOULD fire because /field has a value
  assert.equal(actionFired, true);
  // Error element should be hidden
  const errorEl = container.children[1];
  assert.equal(errorEl.style.display, "none", "error should be hidden after checks pass");
});

test("@checks: @path /local/ fallback reads from local model", () => {
  const state = { components: [
    { id: "root", component: "Column", children: ["tf"] },
    { id: "tf", component: "TextField", label: "Email", value: { "@local": "/local/email" },
      "@checks": [
        { condition: { "@call": "email", args: { value: { "@path": "/local/email" } } }, message: "Invalid email" }
      ]
    },
  ], dataModel: {}, localModel: { local: { email: "test@example.com" } } };
  const renderer = createRenderer(state, () => {});
  const root = new Element("div");
  renderer.renderTree(root);
  const field = root.children[0].children[0];
  const errorEls = (field.children || []).filter(c => c.className && c.className.includes("a2-checks-errors"));
  // Simulate input event to trigger check evaluation
  const input = field.children.find(c => c.tagName === "input" || c.tagName === "textarea") || field.children[1];
  if (input && input.listeners && input.listeners.input) {
    input.value = "test@example.com";
    input.listeners.input();
  }
  // The email check should pass — error should be hidden
  if (errorEls.length > 0) {
    assert.equal(errorEls[0].style.display, "none", "valid email should not show error");
  }
});

test("@accessibility: Text component gets ARIA attributes", () => {
  const { root } = setup([
    { id: "root", component: "Text", text: "Hello",
      "@accessibility": { label: "Greeting", live: "polite" } },
  ], {});
  const el = root.children[0];
  assert.equal(el.attributes["aria-label"], "Greeting");
  assert.equal(el.attributes["aria-live"], "polite");
});
