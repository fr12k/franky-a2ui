//! Validation tests for the a2ui module — tests the public API directly.

const std = @import("std");
const a2ui = @import("a2ui");
const testing = std.testing;

fn parse(a: std.mem.Allocator, s: []const u8) !std.json.Value {
    var p = try std.json.parseFromSlice(std.json.Value, a, s, .{});
    defer p.deinit();
    return try a2ui.deepCopy(a, p.value);
}

fn freeVal(a: std.mem.Allocator, v: std.json.Value) void {
    a2ui.freeCopy(a, v);
}

fn expectOk(result: std.mem.Allocator, scratch: std.mem.Allocator, json: []const u8) !void {
    const v = try parse(scratch, json);
    const items = v.array.items;
    if (try a2ui.validateComponents(result, scratch, items)) |e| {
        result.free(e);
        return error.TestUnexpectedResult;
    }
}

fn expectErr(result: std.mem.Allocator, scratch: std.mem.Allocator, json: []const u8, expect_substr: []const u8) !void {
    const v = try parse(scratch, json);
    const items = v.array.items;
    const err = (try a2ui.validateComponents(result, scratch, items)) orelse {
        std.debug.print("expected error containing '{s}' but validation passed\n", .{expect_substr});
        return error.TestUnexpectedResult;
    };
    defer result.free(err);
    if (std.mem.indexOf(u8, err, expect_substr) == null) {
        std.debug.print("error '{s}' does not contain '{s}'\n", .{ err, expect_substr });
        return error.TestUnexpectedResult;
    }
}

test "validateComponents accepts a valid surface" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectOk(testing.allocator, arena.allocator(),
        \\[{"id":"root","component":"Column","children":["t"]},
        \\{"id":"t","component":"Text","text":"hello"}]
    );
}

test "validateComponents rejects unknown component" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectErr(testing.allocator, arena.allocator(),
        \\[{"id":"x","component":"MadeUp"}]
    , "unknown component");
}

test "validateComponents rejects duplicate ids" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectErr(testing.allocator, arena.allocator(),
        \\[{"id":"x","component":"Text","text":"a"},
        \\{"id":"x","component":"Text","text":"b"}]
    , "duplicate component id");
}

test "validateComponents rejects missing id" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectErr(testing.allocator, arena.allocator(),
        \\[{"component":"Text","text":"a"}]
    , "component missing");
}

test "validBoundPointer rejects root and unsafe segments" {
    try testing.expect(!a2ui.validBoundPointer("/"));
    try testing.expect(!a2ui.validBoundPointer(""));
    try testing.expect(!a2ui.validBoundPointer("/__proto__/x"));
    try testing.expect(!a2ui.validBoundPointer("/constructor/x"));
    try testing.expect(a2ui.validBoundPointer("/safe/path"));
    try testing.expect(a2ui.validBoundPointer("/a~1b/~0c"));
}

test "validEditableBinding accepts @path and /local/ @local" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p1 = try parse(a, "{\"@path\":\"/form/name\"}");
    try testing.expect(a2ui.validEditableBinding(p1));

    const p2 = try parse(a, "{\"@local\":\"/local/form/name\"}");
    try testing.expect(a2ui.validEditableBinding(p2));
}

test "validEditableBinding rejects root and non-local @local" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p1 = try parse(a, "{\"@path\":\"/\"}");
    try testing.expect(!a2ui.validEditableBinding(p1));

    const p2 = try parse(a, "{\"@local\":\"/form/name\"}");
    try testing.expect(!a2ui.validEditableBinding(p2));
}

test "validateDynamicString rejects over-limit strings" {
    const long: [16385]u8 = @splat('x');
    const v: std.json.Value = .{ .string = &long };
    const err = (try a2ui.validateDynamicString(testing.allocator, v, "/text")) orelse return error.TestUnexpectedResult;
    defer testing.allocator.free(err);
    try testing.expect(std.mem.indexOf(u8, err, "16384 byte limit") != null);
}

test "Alert validates literal and bound text and the closed tone enum" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectOk(testing.allocator, a,
        \\[{"id":"msg","component":"Alert","text":"Build failed","tone":"error"}]
    );
    try expectOk(testing.allocator, a,
        \\[{"id":"msg","component":"Alert","text":{"@path":"/status/message"}}]
    );
    try expectErr(testing.allocator, a,
        \\[{"id":"msg","component":"Alert"}]
    , "/text");
    try expectErr(testing.allocator, a,
        \\[{"id":"msg","component":"Alert","text":"ok","tone":"neutral"}]
    , "/tone");
}

test "deepCopy and freeCopy round-trip" {
    const a = testing.allocator;
    const v = try parse(a, "{\"a\":[1,\"two\",true,null],\"b\":{}}");
    defer freeVal(a, v);
    const copy = try a2ui.deepCopy(a, v);
    defer freeVal(a, copy);
    try testing.expect(copy == .object);
    try testing.expect(copy.object.get("a").? == .array);
    try testing.expect(copy.object.get("a").?.array.items.len == 4);
}

test "mergeJson deep-merges objects" {
    const a = testing.allocator;
    var dst = try parse(a, "{\"a\":1,\"b\":{\"x\":1}}");
    defer freeVal(a, dst);
    const src = try parse(a, "{\"b\":{\"y\":2},\"c\":3}");
    defer freeVal(a, src);
    try a2ui.mergeJson(a, &dst, src);
    try testing.expect(dst.object.get("a").?.integer == 1);
    try testing.expect(dst.object.get("b").?.object.get("x").?.integer == 1);
    try testing.expect(dst.object.get("b").?.object.get("y").?.integer == 2);
    try testing.expect(dst.object.get("c").?.integer == 3);
}

test "known_components includes Alert" {
    var found_alert = false;
    for (a2ui.known_components) |comp| {
        if (std.mem.eql(u8, comp, "Alert")) found_alert = true;
    }
    try testing.expect(found_alert);
}

test "known_components includes all v1.0 components" {
    const v1_components = [_][]const u8{
        "Image", "Icon", "Video", "AudioPlayer", "List", "Divider",
        "Tabs", "Modal", "ChoicePicker", "Slider", "DateTimeInput",
    };
    for (v1_components) |name| {
        var found = false;
        for (a2ui.known_components) |comp| {
            if (std.mem.eql(u8, comp, name)) { found = true; break; }
        }
        if (!found) {
            std.debug.print("expected v1.0 component '{s}' not in known_components\n", .{name});
            return error.TestUnexpectedResult;
        }
    }
}

test "Button accepts v1.0 child property" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectOk(testing.allocator, arena.allocator(),
        \\[{"id":"root","component":"Column","children":["btn"]},
        \\{"id":"btn","component":"Button","child":"btnLabel",
        \\"action": {"event": {"name": "click"}}},
        \\{"id":"btnLabel","component":"Text","text":"Click me"}]
    );
}

test "Button rejects missing child and label" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectErr(testing.allocator, arena.allocator(),
        \\[{"id":"btn","component":"Button","action":{"event":{"name":"x"}}}]
    , "child");
}

test "CheckBox accepts v1.0 value property" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectOk(testing.allocator, arena.allocator(),
        \\[{"id":"c","component":"CheckBox","label":"OK","value":true}]
    );
}

test "CheckBox accepts legacy checked property" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectOk(testing.allocator, arena.allocator(),
        \\[{"id":"c","component":"CheckBox","label":"OK","checked":true}]
    );
}

test "Text variant validates enum" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectOk(testing.allocator, arena.allocator(),
        \\[{"id":"t","component":"Text","text":"hi","variant":"caption"}]
    );
    try expectErr(testing.allocator, arena.allocator(),
        \\[{"id":"t","component":"Text","text":"hi","variant":"h1"}]
    , "variant");
}

test "TextField validates placeholder and variant" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectOk(testing.allocator, arena.allocator(),
        \\[{"id":"f","component":"TextField","label":"Name","value":{"@path":"/n"},"placeholder":"Enter...","variant":"longText"}]
    );
    try expectErr(testing.allocator, arena.allocator(),
        \\[{"id":"f","component":"TextField","label":"Name","value":{"@path":"/n"},"variant":"bad"}]
    , "variant");
}

test "Image validates url and optional props" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectOk(testing.allocator, arena.allocator(),
        \\[{"id":"img","component":"Image","url":"https://example.com/a.png","fit":"cover","variant":"avatar"}]
    );
    try expectErr(testing.allocator, arena.allocator(),
        \\[{"id":"img","component":"Image","fit":"cover"}]
    , "url");
    try expectErr(testing.allocator, arena.allocator(),
        \\[{"id":"img","component":"Image","url":"x","fit":"bad"}]
    , "fit");
}

test "Icon validates name" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectOk(testing.allocator, arena.allocator(),
        \\[{"id":"ic","component":"Icon","name":"home"}]
    );
    try expectOk(testing.allocator, arena.allocator(),
        \\[{"id":"ic","component":"Icon","name":{"svgPath":"M0 0L10 10"}}]
    );
    try expectErr(testing.allocator, arena.allocator(),
        \\[{"id":"ic","component":"Icon"}]
    , "name");
}

test "Divider validates axis enum" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectOk(testing.allocator, arena.allocator(),
        \\[{"id":"d","component":"Divider","axis":"vertical"}]
    );
    try expectErr(testing.allocator, arena.allocator(),
        \\[{"id":"d","component":"Divider","axis":"diagonal"}]
    , "axis");
}

test "Tabs validates tabs array" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectOk(testing.allocator, arena.allocator(),
        \\[{"id":"t","component":"Tabs","tabs":[{"label":"A","child":"a"},{"label":"B","child":"b"}]},
        \\{"id":"a","component":"Text","text":"A"},
        \\{"id":"b","component":"Text","text":"B"}]
    );
    try expectErr(testing.allocator, arena.allocator(),
        \\[{"id":"t","component":"Tabs"}]
    , "tabs");
}

test "Modal validates trigger and content" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectOk(testing.allocator, arena.allocator(),
        \\[{"id":"m","component":"Modal","trigger":"btn","content":"panel"},
        \\{"id":"btn","component":"Button","label":"Open","action":{"event":{"name":"x"}}},
        \\{"id":"panel","component":"Text","text":"Modal content"}]
    );
    try expectErr(testing.allocator, arena.allocator(),
        \\[{"id":"m","component":"Modal","trigger":"btn"}]
    , "content");
}

test "ChoicePicker validates variant, options, value" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectOk(testing.allocator, arena.allocator(),
        \\[{"id":"cp","component":"ChoicePicker","variant":"multipleSelection",
        \\"options":[{"value":"a","label":"A"},{"value":"b","label":"B"}],"value":["a"]}]
    );
    try expectErr(testing.allocator, arena.allocator(),
        \\[{"id":"cp","component":"ChoicePicker","options":[],"value":[]}]
    , "variant");
}

test "Slider validates max and value" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectOk(testing.allocator, arena.allocator(),
        \\[{"id":"s","component":"Slider","min":0,"max":100,"value":50}]
    );
    try expectErr(testing.allocator, arena.allocator(),
        \\[{"id":"s","component":"Slider","value":50}]
    , "max");
}

test "DateTimeInput validates value binding" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectOk(testing.allocator, arena.allocator(),
        \\[{"id":"dt","component":"DateTimeInput","value":{"@path":"/date"},"enableTime":true}]
    );
    try expectErr(testing.allocator, arena.allocator(),
        \\[{"id":"dt","component":"DateTimeInput"}]
    , "value");
}

// --- Phase 5 tests ---

test "@call function binding accepted in DynamicString" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectOk(testing.allocator, arena.allocator(),
        \\[{"id":"t","component":"Text","text":{"@call":"formatString","args":{"value":"Hello ${/name}"}}}]
    );
}

test "@call with unknown property rejected" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectErr(testing.allocator, arena.allocator(),
        \\[{"id":"t","component":"Text","text":{"@call":"formatString","args":{"value":"hi"},"extra":"bad"}}]
    , "unknown property");
}

test "@checks accepted on TextField" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectOk(testing.allocator, arena.allocator(),
        \\[{"id":"tf","component":"TextField","label":"Email","value":{"@path":"/email"},
        \\"@checks":[{"condition":{"@call":"required","args":{"value":{"@path":"/email"}}},"message":"Required"}]}]
    );
}

test "@checks accepted on Button" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectOk(testing.allocator, arena.allocator(),
        \\[{"id":"btn","component":"Button","child":"lbl","action":{"event":{"name":"submit"}},
        \\"@checks":[{"condition":{"@call":"required","args":{"value":{"@path":"/terms"}}}}]},
        \\{"id":"lbl","component":"Text","text":"Submit"}]
    );
}

test "@checks rejected on non-checkable component" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectErr(testing.allocator, arena.allocator(),
        \\[{"id":"t","component":"Text","text":"hi","@checks":[{"condition":{"@call":"required","args":{"value":{"@path":"/x"}}}}]}]
    , "not supported");
}

test "@checks rejects unknown property" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectErr(testing.allocator, arena.allocator(),
        \\[{"id":"tf","component":"TextField","label":"L","value":{"@path":"/x"},
        \\"@checks":[{"condition":{"@call":"required","args":{"value":{"@path":"/x"}}},"message":"M","extra":"bad"}]}]
    , "unknown property");
}

test "@checks rejects missing condition" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectErr(testing.allocator, arena.allocator(),
        \\[{"id":"tf","component":"TextField","label":"L","value":{"@path":"/x"},
        \\"@checks":[{"message":"M"}]}]
    , "condition");
}

test "@metadata.extensions accepted with valid keys" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectOk(testing.allocator, arena.allocator(),
        \\[{"id":"t","component":"Text","text":"hi","@metadata":{"extensions":{"custom_theme":{"variant":"dark"}}}}]
    );
}

test "@metadata.extensions rejected with invalid UAX31 key" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectErr(testing.allocator, arena.allocator(),
        \\[{"id":"t","component":"Text","text":"hi","@metadata":{"extensions":{"invalid-key":true}}}]
    , "UAX");
}

test "@accessibility accepted with valid attributes" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectOk(testing.allocator, arena.allocator(),
        \\[{"id":"t","component":"Text","text":"hi","@accessibility":{"label":"Greeting","live":"polite"}}]
    );
}

test "@accessibility rejected with invalid live value" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectErr(testing.allocator, arena.allocator(),
        \\[{"id":"t","component":"Text","text":"hi","@accessibility":{"live":"loud"}}]
    , "live");
}

test "@catalogId accepted as string" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectOk(testing.allocator, arena.allocator(),
        \\[{"id":"t","component":"Text","text":"hi","@catalogId":"https://example.com/catalog.json"}]
    );
}

test "template ChildList accepted in children" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectOk(testing.allocator, arena.allocator(),
        \\[{"id":"root","component":"Column","children":[{"componentId":"item","path":"/items"}]},
        \\{"id":"item","component":"Text","text":"template"}]
    );
}

test "template ChildList rejected with invalid path" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectErr(testing.allocator, arena.allocator(),
        \\[{"id":"root","component":"Column","children":[{"componentId":"item","path":"not-a-pointer"}]},
        \\{"id":"item","component":"Text","text":"x"}]
    , "path");
}

test "action.functionCall accepted" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectOk(testing.allocator, arena.allocator(),
        \\[{"id":"btn","component":"Button","child":"lbl","action":{"functionCall":{"@call":"openUrl","args":{"url":"https://example.com"}}}},
        \\{"id":"lbl","component":"Text","text":"Go"}]
    );
}

test "action rejects multiple handlers" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectErr(testing.allocator, arena.allocator(),
        \\[{"id":"btn","component":"Button","child":"lbl","action":{"event":{"name":"x"},"functionCall":{"@call":"openUrl","args":{"url":"https://x"}}}},
        \\{"id":"lbl","component":"Text","text":"Go"}]
    , "exactly one");
}

test "function regex requires pattern arg" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectErr(testing.allocator, arena.allocator(),
        \\[{"id":"tf","component":"TextField","label":"L","value":{"@path":"/x"},
        \\"@checks":[{"condition":{"@call":"regex","args":{"value":{"@path":"/x"}}}}]}]
    , "pattern");
}

test "function length requires min or max" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectErr(testing.allocator, arena.allocator(),
        \\[{"id":"tf","component":"TextField","label":"L","value":{"@path":"/x"},
        \\"@checks":[{"condition":{"@call":"length","args":{"value":{"@path":"/x"}}}}]}]
    , "min");
}

test "function pluralize requires one and other" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectErr(testing.allocator, arena.allocator(),
        \\[{"id":"t","component":"Text","text":{"@call":"pluralize","args":{"value":5,"one":"item"}}}]
    , "other");
}

test "Slider steps must be positive" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try expectErr(testing.allocator, arena.allocator(),
        \\[{"id":"s","component":"Slider","min":0,"max":10,"steps":0,"value":5}]
    , "steps");
    try expectErr(testing.allocator, arena.allocator(),
        \\[{"id":"s","component":"Slider","min":0,"max":10,"steps":"five","value":5}]
    , "steps");
}

test "checkable_components contains expected names" {
    const expected = [_][]const u8{ "TextField", "ChoicePicker", "Slider", "CheckBox", "DateTimeInput", "Button" };
    for (expected) |name| {
        var found = false;
        for (a2ui.checkable_components) |c| {
            if (std.mem.eql(u8, c, name)) { found = true; break; }
        }
        if (!found) return error.TestUnexpectedResult;
    }
}

test "known_functions contains expected names" {
    const expected = [_][]const u8{ "required", "regex", "length", "numeric", "email", "formatString", "formatNumber", "formatCurrency", "formatDate", "pluralize", "openUrl", "and", "or", "not" };
    for (expected) |name| {
        var found = false;
        for (a2ui.known_functions) |f| {
            if (std.mem.eql(u8, f, name)) { found = true; break; }
        }
        if (!found) return error.TestUnexpectedResult;
    }
}
