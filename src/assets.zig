//! Renderer assets — embedded from the a2ui package so dependents
//! can access renderer JS/CSS/presenter without @embedFile path coupling.
//!
//! Usage in dependent code:
//!   const assets = @import("a2ui").assets;
//!   const renderer_js = assets.renderer_js;
//!   const css = assets.css;
//!   const presenter_js = assets.presenter_js;

pub const renderer_js: []const u8 = @embedFile("../renderer/a2ui-renderer.js");
pub const css: []const u8 = @embedFile("../renderer/a2ui.css");
pub const presenter_js: []const u8 = @embedFile("../renderer/a2ui-presenter.js");
