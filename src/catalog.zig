//! Component catalog — known component names and the main batch validator.
//!
//! Pure validation: takes an allocator and JSON component array, returns
//! an allocated error string on failure or null on success. No side effects.

const std = @import("std");
const limits = @import("limits.zig");
const validation = @import("validation.zig");
const table = @import("table.zig");

const validateDynamicString = validation.validateDynamicString;
const validSingleBinding = validation.validSingleBinding;
const validEditableBinding = validation.validEditableBinding;
const validBoundPointer = validation.validBoundPointer;
const validationError = validation.validationError;
const validateFunctionCall = validation.validateFunctionCall;
const validateChecks = validation.validateChecks;
const validateMetadata = validation.validateMetadata;
const validateAccessibility = validation.validateAccessibility;
const isValidUAX31 = validation.isValidUAX31;

pub const known_components = [_][]const u8{
    "Column", "Row", "Text", "Button", "TextField", "CheckBox",
    "Card", "ToolCall", "CodeBlock", "Diff", "ThinkingBlock",
    "StreamingText", "DataTable", "Badge", "Progress", "Alert",
    "Image", "Icon", "Video", "AudioPlayer", "List", "Divider",
    "Tabs", "Modal", "ChoicePicker", "Slider", "DateTimeInput",
};

/// Components that support @checks per the A2UI v1.0 spec.
pub const checkable_components = [_][]const u8{
    "TextField", "ChoicePicker", "Slider", "CheckBox", "DateTimeInput", "Button",
};

fn isCheckable(name: []const u8) bool {
    for (checkable_components) |c| if (std.mem.eql(u8, c, name)) return true;
    return false;
}

fn isKnownComponent(name: []const u8) bool {
    for (known_components) |k| if (std.mem.eql(u8, k, name)) return true;
    return false;
}

fn isOneOf(value: []const u8, allowed: []const []const u8) bool {
    for (allowed) |a| if (std.mem.eql(u8, value, a)) return true;
    return false;
}

/// Validate a component batch (adjacency list). Returns an allocated
/// error string on failure, null on success. Caller frees the error string
/// with `result_alloc`. Temporary allocations use `scratch` (an arena
/// the caller creates and frees).
pub fn validateComponents(result_alloc: std.mem.Allocator, scratch: std.mem.Allocator, items: []const std.json.Value) !?[]u8 {
    if (items.len > limits.max_components)
        return validationError(result_alloc, "VALIDATION_FAILED", "/components", "surface exceeds 512 components");
    var ids = std.StringHashMap(void).init(scratch);
    defer ids.deinit();

    // Pass 1: shape + id collection.
    for (items, 0..) |c, i| {
        const path_prefix = try std.fmt.allocPrint(scratch, "/components/{d}", .{i});
        if (c != .object)
            return try validationError(result_alloc, "VALIDATION_FAILED", path_prefix, "component must be an object");
        const id_v = c.object.get("id") orelse
            return try validationError(result_alloc, "VALIDATION_FAILED", path_prefix, "component missing \"id\"");
        if (id_v != .string or id_v.string.len == 0)
            return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/id", .{path_prefix}), "id must be a non-empty string");
        const gop = try ids.getOrPut(id_v.string);
        if (gop.found_existing)
            return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/id", .{path_prefix}), "duplicate component id");
        const comp_v = c.object.get("component") orelse
            return try validationError(result_alloc, "VALIDATION_FAILED", path_prefix, "component missing \"component\" type");
        if (comp_v != .string)
            return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/component", .{path_prefix}), "component type must be a string");
        if (!isKnownComponent(comp_v.string))
            return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/component", .{path_prefix}), try std.fmt.allocPrint(scratch, "unknown component \"{s}\" — catalog: {s}", .{ comp_v.string, try std.mem.join(scratch, ", ", &known_components) }));
    }

    // Pass 2: structural references + per-type prop validation.
    for (items, 0..) |c, i| {
        const path_prefix = try std.fmt.allocPrint(scratch, "/components/{d}", .{i});
        const comp = c.object.get("component").?.string;

        // --- Common envelope properties (Phase 5) ---
        if (c.object.get("@catalogId")) |cid| {
            if (cid != .string or cid.string.len == 0)
                return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/@catalogId", .{path_prefix}), "@catalogId must be a non-empty string");
        }
        if (c.object.get("@accessibility")) |a11y| {
            if (try validateAccessibility(result_alloc, a11y, try std.fmt.allocPrint(scratch, "{s}/@accessibility", .{path_prefix}))) |e| return e;
        }
        if (c.object.get("@metadata")) |meta| {
            if (try validateMetadata(result_alloc, meta, try std.fmt.allocPrint(scratch, "{s}/@metadata", .{path_prefix}))) |e| return e;
        }
        // @checks: only on checkable components
        if (c.object.get("@checks")) |checks| {
            if (!isCheckable(comp))
                return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/@checks", .{path_prefix}), try std.fmt.allocPrint(scratch, "@checks is not supported on component \"{s}\" (checkable: {s})", .{ comp, try std.mem.join(scratch, ", ", &checkable_components) }));
            if (try validateChecks(result_alloc, checks, try std.fmt.allocPrint(scratch, "{s}/@checks", .{path_prefix}))) |e| return e;
        }

        if (c.object.get("visible")) |visible| {
            switch (visible) {
                .bool => {},
                .object => if (!validSingleBinding(visible))
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/visible", .{path_prefix}), "visible must be a boolean or a single @path/@local JSON pointer binding"),
                else => return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/visible", .{path_prefix}), "visible must be a boolean or a single @path/@local JSON pointer binding"),
            }
        }

        if (c.object.get("children")) |ch| {
            if (ch != .array)
                return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/children", .{path_prefix}), "children must be an array of component ids or a template ChildList");
            for (ch.array.items, 0..) |kid, k| {
                if (kid == .string) continue; // static ID ref
                // Template ChildList item: {componentId, path}
                if (kid == .object and kid.object.get("componentId") != null and kid.object.get("path") != null) {
                    const cid_val = kid.object.get("componentId").?;
                    const path_val = kid.object.get("path").?;
                    if (cid_val != .string or cid_val.string.len == 0)
                        return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/children/{d}/componentId", .{ path_prefix, k }), "template ChildList componentId must be a non-empty string");
                    if (path_val != .string or !validBoundPointer(path_val.string))
                        return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/children/{d}/path", .{ path_prefix, k }), "template ChildList path must be a valid non-root JSON pointer");
                    // No extra keys allowed
                    if (kid.object.count() != 2)
                        return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/children/{d}", .{ path_prefix, k }), "template ChildList item must have exactly componentId and path");
                    continue;
                }
                return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/children/{d}", .{ path_prefix, k }), "child must be a component id string or a template ChildList ({componentId, path})");
            }
        }
        if (c.object.get("child")) |ch| {
            if (ch != .string)
                return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/child", .{path_prefix}), "child must be a component id string");
        }

        if (std.mem.eql(u8, comp, "Text")) {
            const t = c.object.get("text") orelse
                return try validationError(result_alloc, "VALIDATION_FAILED", path_prefix, "Text component requires \"text\"");
            if (try validateDynamicString(result_alloc, t, try std.fmt.allocPrint(scratch, "{s}/text", .{path_prefix}))) |e| return e;
            if (c.object.get("variant")) |v| {
                if (v != .string or !isOneOf(v.string, &.{ "caption", "body" }))
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/variant", .{path_prefix}), "Text.variant must be \"caption\" or \"body\"");
            }
        } else if (std.mem.eql(u8, comp, "Button")) {
            // v1.0: Button uses "child" (ID ref to Text/Icon). Legacy "label" accepted.
            const child_opt = c.object.get("child");
            const label_opt = c.object.get("label");
            if (child_opt == null and label_opt == null)
                return try validationError(result_alloc, "VALIDATION_FAILED", path_prefix, "Button component requires \"child\" (component id) or legacy \"label\"");
            if (child_opt) |ch| {
                if (ch != .string or ch.string.len == 0)
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/child", .{path_prefix}), "Button.child must be a non-empty component id string");
            } else if (label_opt) |l| {
                if (try validateDynamicString(result_alloc, l, try std.fmt.allocPrint(scratch, "{s}/label", .{path_prefix}))) |e| return e;
            }
            if (c.object.get("variant")) |v| {
                if (v != .string or !isOneOf(v.string, &.{ "default", "primary", "borderless" }))
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/variant", .{path_prefix}), "Button.variant must be \"default\", \"primary\", or \"borderless\"");
            }
            if (c.object.get("action")) |act| {
                if (act != .object)
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/action", .{path_prefix}), "action must be an object");
                const ev_opt = act.object.get("event");
                const local_opt = act.object.get("local");
                const fcall_opt = act.object.get("functionCall");
                // Must have exactly one of event, local, or functionCall
                const count = @as(u8, @intFromBool(ev_opt != null)) +
                    @as(u8, @intFromBool(local_opt != null)) +
                    @as(u8, @intFromBool(fcall_opt != null));
                if (count != 1 or act.object.count() != 1)
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/action", .{path_prefix}), "action must contain exactly one of event, local, or functionCall");
                if (local_opt) |local| {
                    if (try validateLocalAction(result_alloc, scratch, local, try std.fmt.allocPrint(scratch, "{s}/action/local", .{path_prefix}))) |e| return e;
                } else if (fcall_opt) |fcall| {
                    if (try validateFunctionCall(result_alloc, fcall, try std.fmt.allocPrint(scratch, "{s}/action/functionCall", .{path_prefix}))) |e| return e;
                } else if (ev_opt) |ev| {
                    if (ev != .object)
                        return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/action/event", .{path_prefix}), "action.event must be an object");
                    const name = ev.object.get("name") orelse
                        return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/action/event/name", .{path_prefix}), "action.event requires \"name\"");
                    if (name != .string or name.string.len == 0)
                        return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/action/event/name", .{path_prefix}), "action.event.name must be a non-empty string");
                    if (ev.object.get("userMessage")) |um| {
                        if (um != .string)
                            return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/action/event/userMessage", .{path_prefix}), "action.event.userMessage must be a string");
                    }
                    if (ev.object.get("context")) |ctx| {
                        if (ctx != .object)
                            return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/action/event/context", .{path_prefix}), "action.event.context must be an object of literal values or single-key {\"@path\": \"/...\"} bindings");
                        var ctx_it = ctx.object.iterator();
                        while (ctx_it.next()) |entry| {
                            const cv = entry.value_ptr.*;
                            if (cv == .object and cv.object.get("@path") != null and !validSingleBinding(cv))
                                return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/action/event/context", .{path_prefix}), "context binding must be a single-key {\"@path\": \"/...\"} with a valid non-root JSON pointer of at most 512 bytes");
                        }
                    }
                }
            }
        } else if (std.mem.eql(u8, comp, "TextField")) {
            const l = c.object.get("label") orelse
                return try validationError(result_alloc, "VALIDATION_FAILED", path_prefix, "TextField component requires \"label\"");
            if (try validateDynamicString(result_alloc, l, try std.fmt.allocPrint(scratch, "{s}/label", .{path_prefix}))) |e| return e;
            const v = c.object.get("value") orelse
                return try validationError(result_alloc, "VALIDATION_FAILED", path_prefix, "TextField component requires \"value\" ({\"@path\": \"/...\"} two-way binding)");
            if (!validEditableBinding(v))
                return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/value", .{path_prefix}), "TextField.value must be a single-key @path or @local binding with a writable non-root JSON pointer of at most 512 bytes");
            if (c.object.get("placeholder")) |ph|
                if (try validateDynamicString(result_alloc, ph, try std.fmt.allocPrint(scratch, "{s}/placeholder", .{path_prefix}))) |e| return e;
            if (c.object.get("variant")) |va| {
                if (va != .string or !isOneOf(va.string, &.{ "longText", "number", "shortText", "obscured" }))
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/variant", .{path_prefix}), "TextField.variant must be \"longText\", \"number\", \"shortText\", or \"obscured\"");
            }
        } else if (std.mem.eql(u8, comp, "CheckBox")) {
            const l = c.object.get("label") orelse
                return try validationError(result_alloc, "VALIDATION_FAILED", path_prefix, "CheckBox component requires \"label\"");
            if (try validateDynamicString(result_alloc, l, try std.fmt.allocPrint(scratch, "{s}/label", .{path_prefix}))) |e| return e;
            // v1.0: uses "value" (DynamicBoolean). Legacy "checked" accepted.
            const v = c.object.get("value") orelse c.object.get("checked") orelse
                return try validationError(result_alloc, "VALIDATION_FAILED", path_prefix, "CheckBox component requires \"value\" (boolean or two-way binding) or legacy \"checked\"");
            const vpath = if (c.object.get("value") != null) "value" else "checked";
            switch (v) {
                .bool => {},
                .object => {
                    if (!validEditableBinding(v))
                        return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/{s}", .{ path_prefix, vpath }), "CheckBox value must be a single-key @path or @local binding with a writable non-root JSON pointer (@call is not supported)");
                },
                else => return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/{s}", .{ path_prefix, vpath }), "CheckBox value must be a boolean or a {\"@path\": \"/...\"} binding"),
            }
        } else if (std.mem.eql(u8, comp, "Card")) {
            // v1.0: Card uses "child" (single ID). Legacy: "children" + title/subtitle.
            if (c.object.get("child")) |ch| {
                if (ch != .string or ch.string.len == 0)
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/child", .{path_prefix}), "Card.child must be a non-empty component id string");
            }
            if (c.object.get("title")) |t|
                if (try validateDynamicString(result_alloc, t, try std.fmt.allocPrint(scratch, "{s}/title", .{path_prefix}))) |e| return e;
            if (c.object.get("subtitle")) |t|
                if (try validateDynamicString(result_alloc, t, try std.fmt.allocPrint(scratch, "{s}/subtitle", .{path_prefix}))) |e| return e;
        } else if (std.mem.eql(u8, comp, "ToolCall")) {
            const n = c.object.get("name") orelse
                return try validationError(result_alloc, "VALIDATION_FAILED", path_prefix, "ToolCall component requires \"name\"");
            if (try validateDynamicString(result_alloc, n, try std.fmt.allocPrint(scratch, "{s}/name", .{path_prefix}))) |e| return e;
            if (c.object.get("args")) |v|
                if (try validateDynamicString(result_alloc, v, try std.fmt.allocPrint(scratch, "{s}/args", .{path_prefix}))) |e| return e;
            if (c.object.get("result")) |v|
                if (try validateDynamicString(result_alloc, v, try std.fmt.allocPrint(scratch, "{s}/result", .{path_prefix}))) |e| return e;
            if (c.object.get("status")) |s| {
                if (s != .string)
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/status", .{path_prefix}), "ToolCall.status must be a string: running | done | error");
                if (!std.mem.eql(u8, s.string, "running") and
                    !std.mem.eql(u8, s.string, "done") and
                    !std.mem.eql(u8, s.string, "error"))
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/status", .{path_prefix}), "ToolCall.status must be one of: running | done | error");
            }
        } else if (std.mem.eql(u8, comp, "CodeBlock")) {
            const code = c.object.get("code") orelse
                return try validationError(result_alloc, "VALIDATION_FAILED", path_prefix, "CodeBlock component requires \"code\"");
            if (try validateDynamicString(result_alloc, code, try std.fmt.allocPrint(scratch, "{s}/code", .{path_prefix}))) |e| return e;
            if (c.object.get("lang")) |v|
                if (try validateDynamicString(result_alloc, v, try std.fmt.allocPrint(scratch, "{s}/lang", .{path_prefix}))) |e| return e;
        } else if (std.mem.eql(u8, comp, "Diff")) {
            const d = c.object.get("diff") orelse
                return try validationError(result_alloc, "VALIDATION_FAILED", path_prefix, "Diff component requires \"diff\" (unified-diff-v1 string)");
            if (try validateDynamicString(result_alloc, d, try std.fmt.allocPrint(scratch, "{s}/diff", .{path_prefix}))) |e| return e;
            if (c.object.get("path")) |v|
                if (try validateDynamicString(result_alloc, v, try std.fmt.allocPrint(scratch, "{s}/path", .{path_prefix}))) |e| return e;
        } else if (std.mem.eql(u8, comp, "ThinkingBlock")) {
            const t = c.object.get("text") orelse
                return try validationError(result_alloc, "VALIDATION_FAILED", path_prefix, "ThinkingBlock component requires \"text\"");
            if (try validateDynamicString(result_alloc, t, try std.fmt.allocPrint(scratch, "{s}/text", .{path_prefix}))) |e| return e;
            if (c.object.get("collapsed")) |v| {
                if (v != .bool)
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/collapsed", .{path_prefix}), "ThinkingBlock.collapsed must be a boolean");
            }
        } else if (std.mem.eql(u8, comp, "Badge")) {
            if (try validateBadgeShape(result_alloc, scratch, c, path_prefix)) |e| return e;
        } else if (std.mem.eql(u8, comp, "Progress")) {
            if (try validateProgressShape(result_alloc, scratch, c, path_prefix)) |e| return e;
        } else if (std.mem.eql(u8, comp, "DataTable")) {
            if (try table.validateTableShape(result_alloc, scratch, c, path_prefix)) |e| return e;
        } else if (std.mem.eql(u8, comp, "Alert")) {
            if (try validateAlertShape(result_alloc, scratch, c, path_prefix)) |e| return e;
        } else if (std.mem.eql(u8, comp, "StreamingText")) {
            const p = c.object.get("path") orelse
                return try validationError(result_alloc, "VALIDATION_FAILED", path_prefix, "StreamingText component requires \"path\" (a data-model JSON pointer the renderer binds to)");
            if (p != .string or p.string.len == 0 or p.string[0] != '/')
                return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/path", .{path_prefix}), "StreamingText.path must be an absolute JSON pointer (\"/...\")");
        } else if (std.mem.eql(u8, comp, "Row") or std.mem.eql(u8, comp, "Column")) {
            if (c.object.get("justify")) |j| {
                if (j != .string or !isOneOf(j.string, &.{ "center", "end", "spaceAround", "spaceBetween", "spaceEvenly", "start", "stretch" }))
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/justify", .{path_prefix}), "Row/Column.justify must be one of: center, end, spaceAround, spaceBetween, spaceEvenly, start, stretch");
            }
            if (c.object.get("align")) |a| {
                if (a != .string or !isOneOf(a.string, &.{ "start", "center", "end", "stretch" }))
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/align", .{path_prefix}), "Row/Column.align must be one of: start, center, end, stretch");
            }
            if (c.object.get("weight")) |w| {
                if (w != .integer and w != .float and w != .number_string)
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/weight", .{path_prefix}), "Row/Column.weight must be a number");
            }
        } else if (std.mem.eql(u8, comp, "Image")) {
            const url = c.object.get("url") orelse
                return try validationError(result_alloc, "VALIDATION_FAILED", path_prefix, "Image component requires \"url\"");
            if (try validateDynamicString(result_alloc, url, try std.fmt.allocPrint(scratch, "{s}/url", .{path_prefix}))) |e| return e;
            if (c.object.get("description")) |d|
                if (try validateDynamicString(result_alloc, d, try std.fmt.allocPrint(scratch, "{s}/description", .{path_prefix}))) |e| return e;
            if (c.object.get("fit")) |f| {
                if (f != .string or !isOneOf(f.string, &.{ "contain", "cover", "fill", "none", "scaleDown" }))
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/fit", .{path_prefix}), "Image.fit must be one of: contain, cover, fill, none, scaleDown");
            }
            if (c.object.get("variant")) |va| {
                if (va != .string or !isOneOf(va.string, &.{ "icon", "avatar", "smallFeature", "mediumFeature", "largeFeature", "header" }))
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/variant", .{path_prefix}), "Image.variant must be one of: icon, avatar, smallFeature, mediumFeature, largeFeature, header");
            }
        } else if (std.mem.eql(u8, comp, "Icon")) {
            const name = c.object.get("name") orelse
                return try validationError(result_alloc, "VALIDATION_FAILED", path_prefix, "Icon component requires \"name\"");
            // name can be: string (icon enum), {svgPath: string}, or DataBinding
            switch (name) {
                .string => {},
                .object => {
                    if (name.object.get("svgPath") != null) {
                        if (name.object.get("svgPath").? != .string)
                            return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/name/svgPath", .{path_prefix}), "Icon.name.svgPath must be a string");
                    } else if (name.object.get("@path") != null) {
                        if (!validSingleBinding(name))
                            return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/name", .{path_prefix}), "Icon.name binding must be a single-key {\"@path\": \"/...\"}");
                    } else
                        return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/name", .{path_prefix}), "Icon.name must be a string, {svgPath: ...}, or {\"@path\": \"/...\"}");
                },
                else => return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/name", .{path_prefix}), "Icon.name must be a string or object"),
            }
        } else if (std.mem.eql(u8, comp, "Video")) {
            const url = c.object.get("url") orelse
                return try validationError(result_alloc, "VALIDATION_FAILED", path_prefix, "Video component requires \"url\"");
            if (try validateDynamicString(result_alloc, url, try std.fmt.allocPrint(scratch, "{s}/url", .{path_prefix}))) |e| return e;
            if (c.object.get("posterUrl")) |p|
                if (try validateDynamicString(result_alloc, p, try std.fmt.allocPrint(scratch, "{s}/posterUrl", .{path_prefix}))) |e| return e;
        } else if (std.mem.eql(u8, comp, "AudioPlayer")) {
            const url = c.object.get("url") orelse
                return try validationError(result_alloc, "VALIDATION_FAILED", path_prefix, "AudioPlayer component requires \"url\"");
            if (try validateDynamicString(result_alloc, url, try std.fmt.allocPrint(scratch, "{s}/url", .{path_prefix}))) |e| return e;
            if (c.object.get("description")) |d|
                if (try validateDynamicString(result_alloc, d, try std.fmt.allocPrint(scratch, "{s}/description", .{path_prefix}))) |e| return e;
        } else if (std.mem.eql(u8, comp, "List")) {
            if (c.object.get("direction")) |d| {
                if (d != .string or !isOneOf(d.string, &.{ "vertical", "horizontal" }))
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/direction", .{path_prefix}), "List.direction must be \"vertical\" or \"horizontal\"");
            }
            if (c.object.get("align")) |a| {
                if (a != .string or !isOneOf(a.string, &.{ "start", "center", "end", "stretch" }))
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/align", .{path_prefix}), "List.align must be one of: start, center, end, stretch");
            }
        } else if (std.mem.eql(u8, comp, "Divider")) {
            if (c.object.get("axis")) |a| {
                if (a != .string or !isOneOf(a.string, &.{ "horizontal", "vertical" }))
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/axis", .{path_prefix}), "Divider.axis must be \"horizontal\" or \"vertical\"");
            }
        } else if (std.mem.eql(u8, comp, "Tabs")) {
            const tabs = c.object.get("tabs") orelse
                return try validationError(result_alloc, "VALIDATION_FAILED", path_prefix, "Tabs component requires \"tabs\" array");
            if (tabs != .array)
                return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/tabs", .{path_prefix}), "Tabs.tabs must be an array");
            for (tabs.array.items, 0..) |tab, ti| {
                if (tab != .object)
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/tabs/{d}", .{ path_prefix, ti }), "each tab must be an object");
                const label = tab.object.get("label") orelse
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/tabs/{d}/label", .{ path_prefix, ti }), "tab requires \"label\"");
                if (label != .string)
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/tabs/{d}/label", .{ path_prefix, ti }), "tab.label must be a string");
                const child = tab.object.get("child") orelse
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/tabs/{d}/child", .{ path_prefix, ti }), "tab requires \"child\" (component id)");
                if (child != .string or child.string.len == 0)
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/tabs/{d}/child", .{ path_prefix, ti }), "tab.child must be a non-empty component id string");
            }
        } else if (std.mem.eql(u8, comp, "Modal")) {
            const trigger = c.object.get("trigger") orelse
                return try validationError(result_alloc, "VALIDATION_FAILED", path_prefix, "Modal component requires \"trigger\" (component id)");
            if (trigger != .string or trigger.string.len == 0)
                return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/trigger", .{path_prefix}), "Modal.trigger must be a non-empty component id string");
            const content = c.object.get("content") orelse
                return try validationError(result_alloc, "VALIDATION_FAILED", path_prefix, "Modal component requires \"content\" (component id)");
            if (content != .string or content.string.len == 0)
                return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/content", .{path_prefix}), "Modal.content must be a non-empty component id string");
        } else if (std.mem.eql(u8, comp, "ChoicePicker")) {
            const variant = c.object.get("variant") orelse
                return try validationError(result_alloc, "VALIDATION_FAILED", path_prefix, "ChoicePicker component requires \"variant\" (\"multipleSelection\" or \"mutuallyExclusive\")");
            if (variant != .string or !isOneOf(variant.string, &.{ "multipleSelection", "mutuallyExclusive" }))
                return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/variant", .{path_prefix}), "ChoicePicker.variant must be \"multipleSelection\" or \"mutuallyExclusive\"");
            const options = c.object.get("options") orelse
                return try validationError(result_alloc, "VALIDATION_FAILED", path_prefix, "ChoicePicker component requires \"options\" array");
            if (options != .array)
                return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/options", .{path_prefix}), "ChoicePicker.options must be an array");
            for (options.array.items, 0..) |opt, oi| {
                if (opt != .object)
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/options/{d}", .{ path_prefix, oi }), "each option must be an object");
                if (opt.object.get("value") == null or opt.object.get("value").? != .string)
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/options/{d}/value", .{ path_prefix, oi }), "option requires \"value\" string");
            }
            const value = c.object.get("value") orelse
                return try validationError(result_alloc, "VALIDATION_FAILED", path_prefix, "ChoicePicker component requires \"value\"");
            // value: DynamicStringList — array of strings or binding
            switch (value) {
                .array => {},
                .object => if (!validSingleBinding(value))
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/value", .{path_prefix}), "ChoicePicker.value must be an array of strings or a single @path/@local binding"),
                else => return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/value", .{path_prefix}), "ChoicePicker.value must be an array of strings or a binding"),
            }
            if (c.object.get("displayStyle")) |ds| {
                if (ds != .string or !isOneOf(ds.string, &.{ "checkbox", "chips" }))
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/displayStyle", .{path_prefix}), "ChoicePicker.displayStyle must be \"checkbox\" or \"chips\"");
            }
            if (c.object.get("filterable")) |f| {
                if (f != .bool)
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/filterable", .{path_prefix}), "ChoicePicker.filterable must be a boolean");
            }
        } else if (std.mem.eql(u8, comp, "Slider")) {
            const max = c.object.get("max") orelse
                return try validationError(result_alloc, "VALIDATION_FAILED", path_prefix, "Slider component requires \"max\" (number)");
            if (max != .integer and max != .float and max != .number_string)
                return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/max", .{path_prefix}), "Slider.max must be a number");
            const value = c.object.get("value") orelse
                return try validationError(result_alloc, "VALIDATION_FAILED", path_prefix, "Slider component requires \"value\"");
            switch (value) {
                .integer, .float, .number_string => {},
                .object => if (!validEditableBinding(value))
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/value", .{path_prefix}), "Slider.value must be a number or a single @path/@local binding"),
                else => return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/value", .{path_prefix}), "Slider.value must be a number or a binding"),
            }
            if (c.object.get("min")) |min| {
                if (min != .integer and min != .float and min != .number_string)
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/min", .{path_prefix}), "Slider.min must be a number");
            }
            if (c.object.get("steps")) |s| {
                if (s != .integer or s.integer < 1)
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/steps", .{path_prefix}), "Slider.steps must be a positive integer");
            }
        } else if (std.mem.eql(u8, comp, "DateTimeInput")) {
            const value = c.object.get("value") orelse
                return try validationError(result_alloc, "VALIDATION_FAILED", path_prefix, "DateTimeInput component requires \"value\"");
            if (!validEditableBinding(value))
                return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/value", .{path_prefix}), "DateTimeInput.value must be a single-key @path or @local binding");
            if (c.object.get("enableDate")) |ed| {
                if (ed != .bool)
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/enableDate", .{path_prefix}), "DateTimeInput.enableDate must be a boolean");
            }
            if (c.object.get("enableTime")) |et| {
                if (et != .bool)
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/enableTime", .{path_prefix}), "DateTimeInput.enableTime must be a boolean");
            }
            if (c.object.get("label")) |l|
                if (try validateDynamicString(result_alloc, l, try std.fmt.allocPrint(scratch, "{s}/label", .{path_prefix}))) |e| return e;
            if (c.object.get("min")) |m| {
                if (m != .string)
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/min", .{path_prefix}), "DateTimeInput.min must be a string (ISO 8601 date/time)");
            }
            if (c.object.get("max")) |m| {
                if (m != .string)
                    return try validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/max", .{path_prefix}), "DateTimeInput.max must be a string (ISO 8601 date/time)");
            }
        }
    }
    return null;
}

fn validateLocalAction(result_alloc: std.mem.Allocator, scratch: std.mem.Allocator, action: std.json.Value, path: []const u8) !?[]u8 {
    if (action != .object)
        return validationError(result_alloc, "VALIDATION_FAILED", path, "local action must be an object");
    const operation = action.object.get("operation") orelse
        return validationError(result_alloc, "VALIDATION_FAILED", path, "local action requires operation");
    const target = action.object.get("path") orelse
        return validationError(result_alloc, "VALIDATION_FAILED", path, "local action requires path");
    if (target != .string or !validBoundPointer(target.string) or !std.mem.startsWith(u8, target.string, "/local/"))
        return validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/path", .{path}), "local action path must be a valid JSON pointer under /local");

    if (operation == .string and std.mem.eql(u8, operation.string, "setPath")) {
        if (action.object.count() != 3)
            return validationError(result_alloc, "VALIDATION_FAILED", path, "setPath requires exactly operation, path, and scalar value");
        var fields = action.object.iterator();
        while (fields.next()) |entry| {
            const key = entry.key_ptr.*;
            if (!std.mem.eql(u8, key, "operation") and !std.mem.eql(u8, key, "path") and !std.mem.eql(u8, key, "value"))
                return validationError(result_alloc, "VALIDATION_FAILED", path, "setPath has an unsupported field");
        }
        const value = action.object.get("value") orelse
            return validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/value", .{path}), "setPath requires a scalar value");
        switch (value) {
            .null, .bool, .string => {},
            .integer => |n| if (n < -1000000 or n > 1000000)
                return validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/value", .{path}), "setPath numeric values must be between -1000000 and 1000000"),
            .float => |n| if (!std.math.isFinite(n) or n < -1000000 or n > 1000000)
                return validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/value", .{path}), "setPath numeric values must be finite and between -1000000 and 1000000"),
            .number_string => return validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/value", .{path}), "setPath numeric values must be finite and between -1000000 and 1000000"),
            else => return validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/value", .{path}), "setPath value must be a JSON scalar"),
        }
        return null;
    }
    if (operation == .string and std.mem.eql(u8, operation.string, "increment")) {
        if (action.object.count() < 2 or action.object.count() > 5)
            return validationError(result_alloc, "VALIDATION_FAILED", path, "increment accepts only operation, path, and optional delta/min/max");
        var fields = action.object.iterator();
        while (fields.next()) |entry| {
            const key = entry.key_ptr.*;
            if (!std.mem.eql(u8, key, "operation") and !std.mem.eql(u8, key, "path") and
                !std.mem.eql(u8, key, "delta") and !std.mem.eql(u8, key, "min") and !std.mem.eql(u8, key, "max"))
                return validationError(result_alloc, "VALIDATION_FAILED", path, "increment has an unsupported field");
        }
        if (action.object.get("delta")) |delta| if (delta != .integer or delta.integer < -1000 or delta.integer > 1000)
            return validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/delta", .{path}), "increment delta must be an integer from -1000 to 1000");
        for ([_][]const u8{ "min", "max" }) |field| {
            if (action.object.get(field)) |bound| if (bound != .integer or bound.integer < -1000000 or bound.integer > 1000000)
                return validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/{s}", .{ path, field }), "increment bounds must be integers from -1000000 to 1000000");
        }
        const min = action.object.get("min");
        const max = action.object.get("max");
        if (min == null and max == null)
            return validationError(result_alloc, "VALIDATION_FAILED", path, "increment requires an explicit min or max bound");
        if (min != null and max != null and min.?.integer > max.?.integer)
            return validationError(result_alloc, "VALIDATION_FAILED", path, "increment min must not exceed max");
        return null;
    }
    return validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/operation", .{path}), "operation must be setPath or increment");
}

fn validateBadgeShape(result_alloc: std.mem.Allocator, scratch: std.mem.Allocator, c: std.json.Value, prefix: []const u8) !?[]u8 {
    const label = c.object.get("label") orelse .null;
    const valid_label = switch (label) {
        .string => |s| s.len <= limits.max_badge_label and std.mem.trim(u8, s, " \t\r\n").len > 0,
        .object => |obj| blk: {
            const p = obj.get("@path") orelse break :blk false;
            break :blk obj.count() == 1 and p == .string and validBoundPointer(p.string);
        },
        else => false,
    };
    if (!valid_label)
        return validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/label", .{prefix}), "Badge.label must be a nonblank string of at most 128 UTF-8 bytes or a single @path binding with a valid non-root JSON pointer of at most 512 bytes");

    if (c.object.get("tone")) |tone| {
        if (tone == .string) {
            for ([_][]const u8{ "neutral", "info", "success", "warning", "error" }) |allowed| {
                if (std.mem.eql(u8, tone.string, allowed)) return null;
            }
        }
        return validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/tone", .{prefix}), "Badge.tone must be neutral, info, success, warning, or error");
    }
    return null;
}

fn validateProgressShape(result_alloc: std.mem.Allocator, scratch: std.mem.Allocator, c: std.json.Value, prefix: []const u8) !?[]u8 {
    const label = c.object.get("label") orelse .null;
    if (label != .string or label.string.len > 128 or std.mem.trim(u8, label.string, " \t\r\n").len == 0)
        return validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/label", .{prefix}), "Progress.label must be a nonblank literal string of at most 128 UTF-8 bytes");

    const value = c.object.get("value") orelse .null;
    const valid = switch (value) {
        .integer => |n| n >= 0 and n <= 100,
        .float => |n| std.math.isFinite(n) and n >= 0 and n <= 100,
        .number_string => |s| blk: {
            const n = std.fmt.parseFloat(f64, s) catch break :blk false;
            break :blk std.math.isFinite(n) and n >= 0 and n <= 100;
        },
        .object => |obj| blk: {
            const p = obj.get("@path") orelse break :blk false;
            break :blk obj.count() == 1 and p == .string and validBoundPointer(p.string);
        },
        else => false,
    };
    if (!valid)
        return validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/value", .{prefix}), "Progress.value must be a finite percentage between 0 and 100, or a single non-root @path binding");
    return null;
}

fn validateAlertShape(result_alloc: std.mem.Allocator, scratch: std.mem.Allocator, c: std.json.Value, prefix: []const u8) !?[]u8 {
    const text = c.object.get("text") orelse .null;
    const valid_text = switch (text) {
        .string => |s| s.len <= limits.max_alert_text and std.mem.trim(u8, s, " \t\r\n").len > 0,
        .object => |obj| blk: {
            const p = obj.get("@path") orelse break :blk false;
            break :blk obj.count() == 1 and p == .string and validBoundPointer(p.string);
        },
        else => false,
    };
    if (!valid_text)
        return validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/text", .{prefix}), "Alert.text must be a nonblank string of at most 512 UTF-8 bytes or a single @path binding with a valid non-root JSON pointer of at most 512 bytes");

    if (c.object.get("tone")) |tone| {
        if (tone == .string) {
            for ([_][]const u8{ "info", "success", "warning", "error" }) |allowed| {
                if (std.mem.eql(u8, tone.string, allowed)) return null;
            }
        }
        return validationError(result_alloc, "VALIDATION_FAILED", try std.fmt.allocPrint(scratch, "{s}/tone", .{prefix}), "Alert.tone must be info, success, warning, or error");
    }
    return null;
}
