# franky-a2ui

Standalone A2UI v1.0 component catalog, validator, and renderer for Zig and the browser.

## Examples

Open these directly in a browser (no server needed):

- [`examples/catalog.html`](examples/catalog.html) — per-component showcase of every
  component in the catalog, rendered live with the real renderer. Interactive components
  (Button, TextField, CheckBox, StreamingText, local actions) are wired up so you can try
  their behavior.
- [`examples/gallery.html`](examples/gallery.html) — JSON playground: paste a component
  array and render it.

## Usage (Zig)

```zig
const a2ui = @import("a2ui");

// Validate a component batch.
const err = try a2ui.catalog.validateComponents(allocator, scratch, items);
// Access embedded renderer assets for a browser host.
const renderer_js = a2ui.assets.renderer_js;
const css = a2ui.assets.css;
```
