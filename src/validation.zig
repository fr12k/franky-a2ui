//! Binding and pointer validation — pure functions, no side effects.
//!
//! Phase 5: supports @call function bindings, @checks, @metadata, @accessibility,
//! @catalogId, template ChildLists, and action.functionCall per A2UI v1.0.

const std = @import("std");
const limits = @import("limits.zig");

/// Known built-in function names from the A2UI v1.0 Basic Catalog.
pub const known_functions = [_][]const u8{
    "required",   "regex",        "length",      "numeric",     "email",
    "formatString", "formatNumber", "formatCurrency", "formatDate", "pluralize",
    "openUrl",    "and",          "or",          "not",
};

/// System functions (prefixed with @).
pub const known_system_functions = [_][]const u8{
    "@index",
};

pub fn isKnownFunction(name: []const u8) bool {
    for (known_functions) |f| if (std.mem.eql(u8, f, name)) return true;
    for (known_system_functions) |f| if (std.mem.eql(u8, f, name)) return true;
    return false;
}

/// A binding object must contain exactly one key, "@path" or "@local",
/// whose value is a valid non-root JSON pointer.
pub fn validSingleBinding(v: std.json.Value) bool {
    if (v != .object or v.object.count() != 1) return false;
    const obj = v.object;
    if (obj.get("@path")) |p| return p == .string and validBoundPointer(p.string);
    if (obj.get("@local")) |p| return p == .string and
        std.mem.startsWith(u8, p.string, "/local/") and validBoundPointer(p.string);
    return false;
}

/// Editable form bindings must be single-key @path or @local pointers
/// that can be written by the client.
pub fn validEditableBinding(v: std.json.Value) bool {
    if (v != .object or v.object.count() != 1) return false;
    const obj = v.object;
    const local = obj.get("@local");
    if (local) |p| return p == .string and
        std.mem.startsWith(u8, p.string, "/local/") and validBoundPointer(p.string);
    const path = obj.get("@path") orelse return false;
    return path == .string and validBoundPointer(path.string);
}

/// Validate a JSON pointer (RFC 6901): must start with '/', be non-root,
/// use valid ~0/~1 escapes, and not contain prototype-chain segments.
pub fn validBoundPointer(path: []const u8) bool {
    if (path.len < 2 or path.len > limits.max_binding_path or path[0] != '/') return false;
    var i: usize = 1;
    while (i <= path.len) {
        const start = i;
        while (i < path.len and path[i] != '/') : (i += 1) {
            if (path[i] == '~') {
                i += 1;
                if (i == path.len or (path[i] != '0' and path[i] != '1')) return false;
            }
        }
        const segment = path[start..i];
        if (std.mem.eql(u8, segment, "__proto__") or
            std.mem.eql(u8, segment, "prototype") or
            std.mem.eql(u8, segment, "constructor")) return false;
        if (i == path.len) break;
        i += 1;
    }
    return true;
}

/// Validate a dynamic string: a literal string (up to max_dynamic_string bytes),
/// a single-key @path/@local binding, or a @call function binding.
/// Returns an allocated error message on failure, null on success.
pub fn validateDynamicString(result_alloc: std.mem.Allocator, v: std.json.Value, path: []const u8) !?[]u8 {
    switch (v) {
        .string => |s| {
            if (s.len > limits.max_dynamic_string)
                return try validationError(result_alloc, "VALIDATION_FAILED", path, "string value exceeds 16384 byte limit");
            return null;
        },
        .object => {
            // @call function binding (Phase 5)
            if (v.object.get("@call") != null)
                return try validateFunctionCall(result_alloc, v, path);
            if (v.object.count() != 1)
                return try validationError(result_alloc, "VALIDATION_FAILED", path, "dynamic value binding must contain exactly one source");
            const p = v.object.get("@path") orelse v.object.get("@local") orelse
                return try validationError(result_alloc, "VALIDATION_FAILED", path, "dynamic value must be a string, a single @path/@local binding, or a @call function");
            if (v.object.count() != 1 or p != .string)
                return try validationError(result_alloc, "VALIDATION_FAILED", path, "dynamic binding must contain one source and a JSON-pointer string");
            if (v.object.get("@local") != null and !std.mem.startsWith(u8, p.string, "/local/"))
                return try validationError(result_alloc, "VALIDATION_FAILED", path, "@local paths must be under /local/");
            if (!validBoundPointer(p.string))
                return try validationError(result_alloc, "VALIDATION_FAILED", path, "dynamic binding path must be a valid non-root JSON pointer");
            return null;
        },
        else => return try validationError(result_alloc, "VALIDATION_FAILED", path, "expected stringOrPath (string, {\"@path\": ...}, or {\"@call\": ...})"),
    }
}

/// Validate a @call function binding object. The object MUST have @call (string),
/// MAY have args (object) and catalogId (string). No other keys are allowed
/// (matching the FunctionCommon + catalog definition shape).
pub fn validateFunctionCall(result_alloc: std.mem.Allocator, v: std.json.Value, path: []const u8) !?[]u8 {
    if (v != .object)
        return try validationError(result_alloc, "VALIDATION_FAILED", path, "function call must be an object");
    const call = v.object.get("@call") orelse
        return try validationError(result_alloc, "VALIDATION_FAILED", path, "function call requires \"@call\" string");
    if (call != .string or call.string.len == 0)
        return try validationError(result_alloc, "VALIDATION_FAILED", fmtPath("{s}/@call", .{path}), "@call must be a non-empty string");
    // Check for unknown envelope keys (only @call, args, catalogId allowed)
    var it = v.object.iterator();
    while (it.next()) |entry| {
        const key = entry.key_ptr.*;
        if (!std.mem.eql(u8, key, "@call") and
            !std.mem.eql(u8, key, "args") and
            !std.mem.eql(u8, key, "catalogId"))
            return try validationError(result_alloc, "VALIDATION_FAILED", path, fmtPath("function call has unknown property \"{s}\" (allowed: @call, args, catalogId)", .{key}));
    }
    if (v.object.get("args")) |args| {
        if (args != .object)
            return try validationError(result_alloc, "VALIDATION_FAILED", fmtPath("{s}/args", .{path}), "function args must be an object");
    }
    if (v.object.get("catalogId")) |cid| {
        if (cid != .string or cid.string.len == 0)
            return try validationError(result_alloc, "VALIDATION_FAILED", fmtPath("{s}/catalogId", .{path}), "catalogId must be a non-empty string");
    }
    // Validate known function arg shapes
    if (try validateKnownFunctionArgs(result_alloc, call.string, v.object.get("args"), path)) |e| return e;
    return null;
}

/// Validate argument shapes for known Basic Catalog functions.
/// This is a structural check — it doesn't evaluate the function, just verifies
/// the args match the expected schema for each built-in function.
fn validateKnownFunctionArgs(result_alloc: std.mem.Allocator, fn_name: []const u8, args_opt: ?std.json.Value, path: []const u8) !?[]u8 {
    const args = args_opt orelse {
        // Functions that require args
        if (std.mem.eql(u8, fn_name, "required") or
            std.mem.eql(u8, fn_name, "regex") or
            std.mem.eql(u8, fn_name, "length") or
            std.mem.eql(u8, fn_name, "numeric") or
            std.mem.eql(u8, fn_name, "email") or
            std.mem.eql(u8, fn_name, "formatString") or
            std.mem.eql(u8, fn_name, "formatNumber") or
            std.mem.eql(u8, fn_name, "formatCurrency") or
            std.mem.eql(u8, fn_name, "formatDate") or
            std.mem.eql(u8, fn_name, "pluralize") or
            std.mem.eql(u8, fn_name, "openUrl"))
            return try validationError(result_alloc, "VALIDATION_FAILED", path, fmtPath("function \"{s}\" requires args", .{fn_name}));
        return null; // and, or, not, @index can have no args
    };
    if (args != .object)
        return try validationError(result_alloc, "VALIDATION_FAILED", path, "function args must be an object");

    // Check for nested objects in arg values (spec rejects these for required)
    if (std.mem.eql(u8, fn_name, "required")) {
        if (args.object.get("value") == null)
            return try validationError(result_alloc, "VALIDATION_FAILED", path, "required requires \"value\" arg");
        const val = args.object.get("value").?;
        if (val == .object and val.object.get("@path") == null and val.object.get("@call") == null and val.object.get("@local") == null)
            return try validationError(result_alloc, "VALIDATION_FAILED", path, "required value arg must not be a plain nested object");
    } else if (std.mem.eql(u8, fn_name, "regex")) {
        if (args.object.get("value") == null)
            return try validationError(result_alloc, "VALIDATION_FAILED", path, "regex requires \"value\" arg");
        if (args.object.get("pattern") == null or args.object.get("pattern").? != .string)
            return try validationError(result_alloc, "VALIDATION_FAILED", path, "regex requires \"pattern\" string arg");
    } else if (std.mem.eql(u8, fn_name, "length")) {
        if (args.object.get("value") == null)
            return try validationError(result_alloc, "VALIDATION_FAILED", path, "length requires \"value\" arg");
        const has_min = args.object.get("min") != null;
        const has_max = args.object.get("max") != null;
        if (!has_min and !has_max)
            return try validationError(result_alloc, "VALIDATION_FAILED", path, "length requires at least \"min\" or \"max\" arg");
        if (has_min) {
            const min = args.object.get("min").?;
            if (min != .integer and min != .float and min != .number_string)
                return try validationError(result_alloc, "VALIDATION_FAILED", path, "length.min must be a number");
        }
        if (has_max) {
            const max = args.object.get("max").?;
            if (max != .integer and max != .float and max != .number_string)
                return try validationError(result_alloc, "VALIDATION_FAILED", path, "length.max must be a number");
        }
    } else if (std.mem.eql(u8, fn_name, "numeric")) {
        if (args.object.get("value") == null)
            return try validationError(result_alloc, "VALIDATION_FAILED", path, "numeric requires \"value\" arg");
        if (args.object.get("min")) |min| {
            if (min != .integer and min != .float and min != .number_string)
                return try validationError(result_alloc, "VALIDATION_FAILED", path, "numeric.min must be a number");
        }
        if (args.object.get("max")) |max| {
            if (max != .integer and max != .float and max != .number_string)
                return try validationError(result_alloc, "VALIDATION_FAILED", path, "numeric.max must be a number");
        }
    } else if (std.mem.eql(u8, fn_name, "email")) {
        if (args.object.get("value") == null)
            return try validationError(result_alloc, "VALIDATION_FAILED", path, "email requires \"value\" arg");
    } else if (std.mem.eql(u8, fn_name, "formatString")) {
        if (args.object.get("value") == null or args.object.get("value").? != .string)
            return try validationError(result_alloc, "VALIDATION_FAILED", path, "formatString requires \"value\" string arg");
    } else if (std.mem.eql(u8, fn_name, "formatNumber")) {
        if (args.object.get("value") == null)
            return try validationError(result_alloc, "VALIDATION_FAILED", path, "formatNumber requires \"value\" arg");
        const val = args.object.get("value").?;
        if (val != .integer and val != .float and val != .number_string)
            return try validationError(result_alloc, "VALIDATION_FAILED", path, "formatNumber.value must be a number");
        if (args.object.get("decimals")) |dec| {
            if (dec != .integer)
                return try validationError(result_alloc, "VALIDATION_FAILED", path, "formatNumber.decimals must be an integer");
        }
    } else if (std.mem.eql(u8, fn_name, "formatCurrency")) {
        if (args.object.get("value") == null)
            return try validationError(result_alloc, "VALIDATION_FAILED", path, "formatCurrency requires \"value\" arg");
        if (args.object.get("currency") == null or args.object.get("currency").? != .string)
            return try validationError(result_alloc, "VALIDATION_FAILED", path, "formatCurrency requires \"currency\" string arg");
    } else if (std.mem.eql(u8, fn_name, "formatDate")) {
        if (args.object.get("value") == null)
            return try validationError(result_alloc, "VALIDATION_FAILED", path, "formatDate requires \"value\" arg");
        if (args.object.get("format")) |fmt| {
            if (fmt != .string)
                return try validationError(result_alloc, "VALIDATION_FAILED", path, "formatDate.format must be a string");
        }
    } else if (std.mem.eql(u8, fn_name, "pluralize")) {
        if (args.object.get("value") == null)
            return try validationError(result_alloc, "VALIDATION_FAILED", path, "pluralize requires \"value\" arg");
        if (args.object.get("one") == null or args.object.get("one").? != .string)
            return try validationError(result_alloc, "VALIDATION_FAILED", path, "pluralize requires \"one\" string arg");
        if (args.object.get("other") == null or args.object.get("other").? != .string)
            return try validationError(result_alloc, "VALIDATION_FAILED", path, "pluralize requires \"other\" string arg");
    } else if (std.mem.eql(u8, fn_name, "openUrl")) {
        if (args.object.get("url") == null or args.object.get("url").? != .string)
            return try validationError(result_alloc, "VALIDATION_FAILED", path, "openUrl requires \"url\" string arg");
    } else if (std.mem.eql(u8, fn_name, "and") or std.mem.eql(u8, fn_name, "or")) {
        if (args.object.get("values") == null or args.object.get("values").? != .array)
            return try validationError(result_alloc, "VALIDATION_FAILED", path, fmtPath("{s} requires \"values\" array arg", .{fn_name}));
    } else if (std.mem.eql(u8, fn_name, "not")) {
        if (args.object.get("value") == null)
            return try validationError(result_alloc, "VALIDATION_FAILED", path, "not requires \"value\" arg");
    } else if (std.mem.eql(u8, fn_name, "@index")) {
        if (args.object.get("offset")) |offset| {
            if (offset != .integer and offset != .float and offset != .number_string)
                return try validationError(result_alloc, "VALIDATION_FAILED", path, "@index.offset must be a number");
        }
    }
    return null;
}

/// Validate a @checks array on a checkable component.
/// Each check is {condition: FunctionCall|DataBinding, message?: string}.
pub fn validateChecks(result_alloc: std.mem.Allocator, v: std.json.Value, path: []const u8) !?[]u8 {
    if (v != .array)
        return try validationError(result_alloc, "VALIDATION_FAILED", path, "@checks must be an array");
    for (v.array.items, 0..) |check, i| {
        const check_path = fmtPath2("{s}/{d}", .{ path, i });
        if (check != .object)
            return try validationError(result_alloc, "VALIDATION_FAILED", check_path, "each check must be an object");
        // Check for unknown keys (only condition and message allowed)
        var it = check.object.iterator();
        while (it.next()) |entry| {
            const key = entry.key_ptr.*;
            if (!std.mem.eql(u8, key, "condition") and !std.mem.eql(u8, key, "message"))
                return try validationError(result_alloc, "VALIDATION_FAILED", check_path, fmtPath("check has unknown property \"{s}\" (allowed: condition, message)", .{key}));
        }
        const condition = check.object.get("condition") orelse
            return try validationError(result_alloc, "VALIDATION_FAILED", check_path, "check requires \"condition\"");
        const cond_path = fmtPath("{s}/condition", .{check_path});
        if (condition == .object) {
            if (condition.object.get("@call") != null) {
                // FunctionCall condition
                if (try validateFunctionCall(result_alloc, condition, cond_path)) |e| return e;
            } else if (condition.object.get("@path") != null or condition.object.get("@local") != null) {
                // DataBinding condition
                if (!validSingleBinding(condition))
                    return try validationError(result_alloc, "VALIDATION_FAILED", cond_path, "condition binding must be a single-key {\"@path\": \"/...\"} or {\"@local\": \"/local/...\"}");
            } else {
                return try validationError(result_alloc, "VALIDATION_FAILED", cond_path, "condition must be a FunctionCall ({\"@call\": ...}) or DataBinding ({\"@path\": ...} or {\"@local\": ...})");
            }
        } else {
            return try validationError(result_alloc, "VALIDATION_FAILED", cond_path, "condition must be an object (FunctionCall or DataBinding)");
        }
        if (check.object.get("message")) |msg| {
            if (msg != .string)
                return try validationError(result_alloc, "VALIDATION_FAILED", fmtPath("{s}/message", .{check_path}), "check.message must be a string");
        }
    }
    return null;
}

/// Validate @metadata.extensions keys against UAX #31 identifier rules.
/// Keys must match ^[\p{XID_Start}_][\p{XID_Continue}]*$ (simplified ASCII subset).
pub fn validateMetadata(result_alloc: std.mem.Allocator, v: std.json.Value, path: []const u8) !?[]u8 {
    if (v != .object)
        return try validationError(result_alloc, "VALIDATION_FAILED", path, "@metadata must be an object");
    // Only "extensions" is allowed
    var it = v.object.iterator();
    while (it.next()) |entry| {
        const key = entry.key_ptr.*;
        if (!std.mem.eql(u8, key, "extensions"))
            return try validationError(result_alloc, "VALIDATION_FAILED", path, fmtPath("@metadata has unknown property \"{s}\" (allowed: extensions)", .{key}));
    }
    if (v.object.get("extensions")) |ext| {
        if (ext != .object)
            return try validationError(result_alloc, "VALIDATION_FAILED", fmtPath("{s}/extensions", .{path}), "metadata.extensions must be an object");
        var ext_it = ext.object.iterator();
        while (ext_it.next()) |entry| {
            const key = entry.key_ptr.*;
            if (!isValidUAX31(key))
                return try validationError(result_alloc, "VALIDATION_FAILED", fmtPath("{s}/extensions/{s}", .{ path, key }), "extension key must be a UAX #31 identifier (start with letter/underscore, continue with letter/digit/underscore)");
        }
    }
    return null;
}

/// Validate @accessibility attributes.
pub fn validateAccessibility(result_alloc: std.mem.Allocator, v: std.json.Value, path: []const u8) !?[]u8 {
    if (v != .object)
        return try validationError(result_alloc, "VALIDATION_FAILED", path, "@accessibility must be an object");
    var it = v.object.iterator();
    while (it.next()) |entry| {
        const key = entry.key_ptr.*;
        if (!std.mem.eql(u8, key, "label") and
            !std.mem.eql(u8, key, "description") and
            !std.mem.eql(u8, key, "live") and
            !std.mem.eql(u8, key, "hidden"))
            return try validationError(result_alloc, "VALIDATION_FAILED", path, fmtPath("@accessibility has unknown property \"{s}\" (allowed: label, description, live, hidden)", .{key}));
    }
    if (v.object.get("live")) |live| {
        if (live != .string or !isOneOf(live.string, &.{ "off", "polite", "assertive" }))
            return try validationError(result_alloc, "VALIDATION_FAILED", fmtPath("{s}/live", .{path}), "@accessibility.live must be \"off\", \"polite\", or \"assertive\"");
    }
    if (v.object.get("hidden")) |hidden| {
        if (hidden != .bool)
            return try validationError(result_alloc, "VALIDATION_FAILED", fmtPath("{s}/hidden", .{path}), "@accessibility.hidden must be a boolean");
    }
    return null;
}

/// Check if a string is a valid UAX #31 identifier (simplified ASCII subset).
/// Must start with a letter or underscore, continue with letter/digit/underscore.
pub fn isValidUAX31(s: []const u8) bool {
    if (s.len == 0) return false;
    const first = s[0];
    if (!std.ascii.isAlphabetic(first) and first != '_') return false;
    for (s[1..]) |c| {
        if (!std.ascii.isAlphanumeric(c) and c != '_') return false;
    }
    return true;
}


/// Format a path suffix into a stack buffer (no allocation needed).
var fmt_buf: [512]u8 = undefined;
var fmt_buf2: [512]u8 = undefined;

/// Format a path into the primary thread-local buffer.
fn fmtPath(comptime fmt: []const u8, args: anytype) []const u8 {
    return std.fmt.bufPrint(&fmt_buf, fmt, args) catch fmt;
}

/// Format a path into the secondary thread-local buffer.
/// Use when the result needs to survive a subsequent fmtPath call.
fn fmtPath2(comptime fmt: []const u8, args: anytype) []const u8 {
    return std.fmt.bufPrint(&fmt_buf2, fmt, args) catch fmt;
}

fn isOneOf(value: []const u8, allowed: []const []const u8) bool {
    for (allowed) |a| if (std.mem.eql(u8, value, a)) return true;
    return false;
}

pub fn validTableString(v: std.json.Value, nonblank: bool) bool {
    return v == .string and v.string.len <= limits.max_table_text and
        (!nonblank or std.mem.trim(u8, v.string, " \t\r\n").len > 0);
}

pub fn validationError(result_alloc: std.mem.Allocator, code: []const u8, path: []const u8, message: []const u8) !?[]u8 {
    const ErrPayload = struct {
        code: []const u8,
        path: []const u8,
        message: []const u8,
    };
    const Wrap = struct { @"error": ErrPayload };
    return try std.json.Stringify.valueAlloc(result_alloc, Wrap{ .@"error" = .{
        .code = code,
        .path = path,
        .message = message,
    } }, .{});
}
