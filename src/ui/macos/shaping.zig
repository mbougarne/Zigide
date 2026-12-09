//! Core Text supplies visual layout for Arabic and mixed-direction editor rows.
//! Positions returned to the editor remain offsets in the original UTF-8.
const std = @import("std");
const dvui = @import("dvui");
const syntax = @import("syntax.zig");
const theme = @import("theme.zig");

const Ref = *const anyopaque;
const Point = extern struct { x: f64, y: f64 };
const Range = extern struct { location: c_long, length: c_long };
const ParagraphSetting = extern struct { specifier: u32, size: usize, value: *const anyopaque };
const BaseDirection = enum(i8) { natural = -1, left_to_right = 0 };
const base_direction_specifier: u32 = 13;
extern fn CTFontCreateCopyWithSymbolicTraits(Ref, f64, ?*const anyopaque, u32, u32) ?Ref;
const utf8: u32 = 0x08000100;
const rgba_premultiplied: u32 = (4 << 12) | 1;

extern var kCTFontAttributeName: Ref;
extern var kCTForegroundColorFromContextAttributeName: Ref;
extern var kCTForegroundColorAttributeName: Ref;
extern var kCTParagraphStyleAttributeName: Ref;
extern var kCFBooleanTrue: Ref;
// These Core Foundation callback tables are borrowed only by address.
extern var kCFTypeDictionaryKeyCallBacks: u8;
extern var kCFTypeDictionaryValueCallBacks: u8;
extern fn CFStringCreateWithBytes(?Ref, [*]const u8, c_long, u32, u8) ?Ref;
extern fn CFDictionaryGetValue(Ref, Ref) ?Ref;
extern fn CFEqual(Ref, Ref) u8;
extern fn CFDictionaryCreate(?Ref, [*]const Ref, [*]const Ref, c_long, ?Ref, ?Ref) ?Ref;
extern fn CFAttributedStringCreate(?Ref, Ref, Ref) ?Ref;
extern fn CFAttributedStringCreateMutableCopy(?Ref, c_long, Ref) ?Ref;
extern fn CFAttributedStringRemoveAttribute(Ref, Range, Ref) void;
extern fn CFAttributedStringSetAttribute(Ref, Range, Ref, Ref) void;
extern fn CFArrayGetCount(Ref) c_long;
extern fn CFArrayGetValueAtIndex(Ref, c_long) Ref;
extern fn CFRelease(Ref) void;
extern fn CTFontCreateWithName(Ref, f64, ?Ref) ?Ref;
extern fn CTParagraphStyleCreate(*const ParagraphSetting, usize) ?Ref;
extern fn CFStringGetRangeOfComposedCharactersAtIndex(Ref, c_long) Range;
extern fn CTTypesetterCreateWithAttributedString(Ref) ?Ref;
extern fn CTTypesetterSuggestLineBreak(Ref, c_long, f64) c_long;
extern fn CTLineCreateWithAttributedString(Ref) ?Ref;
extern fn CTLineGetTypographicBounds(Ref, ?*f64, ?*f64, ?*f64) f64;
extern fn CTLineGetGlyphRuns(Ref) Ref;
extern fn CTLineGetOffsetForStringIndex(Ref, c_long, ?*f64) f64;
extern fn CTLineGetStringIndexForPosition(Ref, Point) c_long;
extern fn CTRunGetAttributes(Ref) Ref;
extern fn CTRunGetStringRange(Ref) Range;
extern fn CTRunGetGlyphCount(Ref) c_long;
extern fn CTRunGetPositions(Ref, Range, *Point) void;
extern fn CTRunGetTypographicBounds(Ref, Range, ?*f64, ?*f64, ?*f64) f64;
extern fn CTLineDraw(Ref, Ref) void;
extern fn CGColorSpaceCreateDeviceRGB() ?Ref;
extern fn CGColorCreateGenericRGB(f64, f64, f64, f64) ?Ref;
extern fn CGColorSpaceRelease(Ref) void;
extern fn CGBitmapContextCreate([*]u8, usize, usize, usize, usize, Ref, u32) ?Ref;
extern fn CGContextRelease(Ref) void;
extern fn CGContextSetRGBFillColor(Ref, f64, f64, f64, f64) void;
extern fn CGContextSetTextPosition(Ref, f64, f64) void;

pub fn needsShaping(text: []const u8) bool {
    const utf = std.unicode.Utf8View.init(text) catch return false;
    var it = utf.iterator();
    while (it.nextCodepoint()) |point| switch (point) {
        0x0590...0x08ff, 0xfb1d...0xfdff, 0xfe70...0xfefc, 0x1ee00...0x1eeff => return true,
        else => {},
    };
    return false;
}

fn string(bytes: []const u8) !Ref {
    return CFStringCreateWithBytes(null, bytes.ptr, @intCast(bytes.len), utf8, 0) orelse error.InvalidText;
}

/// Return a UTF-8 word break measured in the same font as the source row.
pub fn wordBreak(text: []const u8, size: f32, width: f32) !usize {
    if (text.len == 0) return 0;
    const content = try string(text);
    defer CFRelease(content);
    const name = try string("Menlo");
    defer CFRelease(name);
    const font = CTFontCreateWithName(name, size, null) orelse return error.TextLayoutUnavailable;
    defer CFRelease(font);
    const attrs = CFDictionaryCreate(null, &.{kCTFontAttributeName}, &.{font}, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks) orelse return error.TextLayoutUnavailable;
    defer CFRelease(attrs);
    const attributed = CFAttributedStringCreate(null, content, attrs) orelse return error.TextLayoutUnavailable;
    defer CFRelease(attributed);
    const typesetter = CTTypesetterCreateWithAttributedString(attributed) orelse return error.TextLayoutUnavailable;
    defer CFRelease(typesetter);
    const units = CTTypesetterSuggestLineBreak(typesetter, 0, width);
    const end = if (units > 0) units else CFStringGetRangeOfComposedCharactersAtIndex(content, 0).length;
    return utf8Offset(text, end);
}

pub const Line = struct {
    ref: Ref,
    text: []const u8,
    size: f32,
    width: f32,
    ascent: f32,
    descent: f32,
    direction: BaseDirection,
    style_key: ?u64,

    pub fn init(text: []const u8, size: f32) !Line {
        return create(text, size, .natural, &.{});
    }

    pub fn fileName(text: []const u8, size: f32) !Line {
        return create(text, size, .left_to_right, &.{});
    }

    pub fn source(text: []const u8, size: f32) !Line {
        return sourceStyled(text, size, &.{});
    }

    pub fn sourceStyled(text: []const u8, size: f32, highlights: []const syntax.Span) !Line {
        // Zig's comment marker belongs before its body at the source margin.
        const trimmed = std.mem.trimStart(u8, text, " \t");
        return create(text, size, if (std.mem.startsWith(u8, trimmed, "//")) .left_to_right else .natural, highlights);
    }

    fn create(text: []const u8, size: f32, direction: BaseDirection, highlights: []const syntax.Span) !Line {
        const content = try string(text);
        defer CFRelease(content);
        const font_name = try string("Menlo");
        defer CFRelease(font_name);
        const font = CTFontCreateWithName(font_name, size, null) orelse return error.TextLayoutUnavailable;
        defer CFRelease(font);
        const paragraph = CTParagraphStyleCreate(&.{ .specifier = base_direction_specifier, .size = @sizeOf(BaseDirection), .value = &direction }, 1) orelse return error.TextLayoutUnavailable;
        defer CFRelease(paragraph);
        const keys = [_]Ref{ kCTFontAttributeName, kCTForegroundColorFromContextAttributeName, kCTParagraphStyleAttributeName };
        const values = [_]Ref{ font, kCFBooleanTrue, paragraph };
        const traits = CFDictionaryCreate(null, &keys, &values, keys.len, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks) orelse return error.TextLayoutUnavailable;
        defer CFRelease(traits);
        const attributed = CFAttributedStringCreate(null, content, traits) orelse return error.TextLayoutUnavailable;
        defer CFRelease(attributed);
        const styled = if (highlights.len != 0) try styledText(attributed, text, highlights, font) else null;
        defer if (styled) |value| CFRelease(value);
        const line = CTLineCreateWithAttributedString(styled orelse attributed) orelse return error.TextLayoutUnavailable;
        var ascent: f64 = 0;
        var descent: f64 = 0;
        const width = CTLineGetTypographicBounds(line, &ascent, &descent, null);
        return .{ .ref = line, .text = text, .size = size, .width = @floatCast(width), .ascent = @floatCast(ascent), .descent = @floatCast(descent), .direction = direction, .style_key = if (styled != null) styleKey(highlights) else null };
    }

    pub fn deinit(self: Line) void {
        CFRelease(self.ref);
    }

    pub fn caret(self: Line, byte: usize) f32 {
        return self.caretUnit(utf16Offset(self.text[0..byte]));
    }

    pub fn caretUnit(self: Line, index: c_long) f32 {
        return @floatCast(CTLineGetOffsetForStringIndex(self.ref, index, null));
    }

    pub fn hit(self: Line, x: f32) usize {
        const index = CTLineGetStringIndexForPosition(self.ref, .{ .x = x, .y = 0 });
        if (index < 0) return if (@abs(x - self.caret(0)) < @abs(x - self.caret(self.text.len))) 0 else self.text.len;
        return utf8Offset(self.text, index);
    }

    pub fn boxes(self: Line, arena: std.mem.Allocator, from: usize, to: usize) ![]const Span {
        if (from >= to) return &.{};
        const start = utf16Offset(self.text[0..from]);
        const end = utf16Offset(self.text[0..to]);
        var spans: std.ArrayList(Span) = .empty;
        const runs = CTLineGetGlyphRuns(self.ref);
        var index: c_long = 0;
        while (index < CFArrayGetCount(runs)) : (index += 1) {
            const run = CFArrayGetValueAtIndex(runs, index);
            if (CTRunGetGlyphCount(run) == 0) continue;
            const range = CTRunGetStringRange(run);
            const left = @max(start, range.location);
            const right = @min(end, range.location + range.length);
            if (left >= right) continue;
            var origin: Point = .{ .x = 0, .y = 0 };
            CTRunGetPositions(run, .{ .location = 0, .length = 1 }, &origin);
            const run_end = origin.x + CTRunGetTypographicBounds(run, .{ .location = 0, .length = 0 }, null, null, null);
            const a = self.runCaret(left, origin.x, run_end);
            const b = self.runCaret(right, origin.x, run_end);
            try spans.append(arena, .{ .left = @floatCast(@min(a, b)), .right = @floatCast(@max(a, b)) });
        }
        return spans.items;
    }

    fn runCaret(self: Line, index: c_long, left: f64, right: f64) f64 {
        var alternate: f64 = 0;
        const primary = CTLineGetOffsetForStringIndex(self.ref, index, &alternate);
        if (primary >= left - 0.5 and primary <= right + 0.5) return primary;
        return std.math.clamp(alternate, left, right);
    }

    pub fn draw(self: Line, rs: dvui.RectScale, color: dvui.Color) !void {
        const pad: f32 = 2;
        const bounds: dvui.Rect.Physical = .{ .x = rs.r.x, .y = rs.r.y, .w = self.width + 2 * pad, .h = rs.r.h };
        const clipped = bounds.intersect(dvui.clipGet());
        if (clipped.empty()) return;
        const region: dvui.Rect.Physical = .{
            .x = @floor(clipped.x),
            .y = @floor(clipped.y),
            .w = @ceil(clipped.x + clipped.w) - @floor(clipped.x),
            .h = @ceil(clipped.y + clipped.h) - @floor(clipped.y),
        };
        const width: u32 = @intFromFloat(region.w);
        const height: u32 = @intFromFloat(region.h);
        if (width > 8192 or height > 512) return error.TextRasterTooLarge;
        const x = bounds.x - region.x;
        const y = bounds.y - region.y;
        var hash = std.hash.Wyhash.init(0x436f726554657874);
        hash.update(self.text);
        hash.update(std.mem.asBytes(&self.direction));
        hash.update(std.mem.asBytes(&(self.style_key != null)));
        if (self.style_key) |key| hash.update(std.mem.asBytes(&key));
        hash.update(std.mem.asBytes(&self.size));
        hash.update(std.mem.asBytes(&width));
        hash.update(std.mem.asBytes(&height));
        hash.update(std.mem.asBytes(&x));
        hash.update(std.mem.asBytes(&y));
        hash.update(std.mem.asBytes(&bounds.h));
        const cached = dvui.currentWindow().texture_cache.get(hash.final());
        const texture = cached orelse blk: {
            const win = dvui.currentWindow();
            const pixels = try win.arena().alloc(dvui.Color.PMA, @as(usize, width) * height);
            try self.raster(pixels, width, height, x + pad, region.h - y - (bounds.h + self.ascent - self.descent) / 2);
            const tex = try dvui.Texture.create(pixels, .{ .width = width, .height = height });
            win.texture_cache.add(win.gpa, hash.final(), tex) catch tex.destroyLater();
            break :blk tex;
        };
        try dvui.renderTexture(texture, .{ .r = region, .s = rs.s }, .{ .colormod = if (self.style_key != null) .white else color });
    }

    fn raster(self: Line, pixels: []dvui.Color.PMA, width: u32, height: u32, x: f32, y: f32) !void {
        const bitmap = try Bitmap.init(pixels, width, height);
        defer bitmap.deinit();
        bitmap.draw(self, x, y, .white);
    }
};

pub const Bitmap = struct {
    context: Ref,

    pub fn init(pixels: []dvui.Color.PMA, width: u32, height: u32) !Bitmap {
        const bytes = std.mem.sliceAsBytes(pixels);
        @memset(bytes, 0);
        const colorspace = CGColorSpaceCreateDeviceRGB() orelse return error.TextRasterUnavailable;
        defer CGColorSpaceRelease(colorspace);
        const context = CGBitmapContextCreate(bytes.ptr, width, height, 8, @as(usize, width) * 4, colorspace, rgba_premultiplied) orelse return error.TextRasterUnavailable;
        return .{ .context = context };
    }

    pub fn deinit(self: Bitmap) void {
        CGContextRelease(self.context);
    }

    pub fn draw(self: Bitmap, line: Line, x: f32, y: f32, color: dvui.Color) void {
        CGContextSetRGBFillColor(self.context, fraction(color.r), fraction(color.g), fraction(color.b), fraction(color.a));
        CGContextSetTextPosition(self.context, x, y);
        CTLineDraw(line.ref, self.context);
    }

    fn fraction(byte: u8) f64 {
        return @as(f64, @floatFromInt(byte)) / 255;
    }
};

fn styleKey(highlights: []const syntax.Span) u64 {
    var hash = std.hash.Wyhash.init(0);
    hash.update(std.mem.asBytes(&theme.colors.text));
    for (highlights) |span| {
        hash.update(std.mem.asBytes(&span.start));
        hash.update(std.mem.asBytes(&span.end));
        hash.update(std.mem.asBytes(&span.color));
        hash.update(&.{ @intFromBool(span.bold), @intFromBool(span.italic) });
    }
    return hash.final();
}

fn styledText(attributed: Ref, text: []const u8, highlights: []const syntax.Span, font: Ref) !Ref {
    const result = CFAttributedStringCreateMutableCopy(null, 0, attributed) orelse return error.TextLayoutUnavailable;
    errdefer CFRelease(result);
    const full: Range = .{ .location = 0, .length = utf16Offset(text) };
    CFAttributedStringRemoveAttribute(result, full, kCTForegroundColorFromContextAttributeName);
    try setForeground(result, full, theme.colors.text);
    var end: usize = 0;
    var units: c_long = 0;
    var variants: [4]?Ref = @splat(null);
    defer for (variants) |variant| if (variant) |ref| CFRelease(ref);
    for (highlights) |span| {
        const start = units + utf16Offset(text[end..span.start]);
        const length = utf16Offset(text[span.start..span.end]);
        const range: Range = .{ .location = start, .length = length };
        try setForeground(result, range, span.color);
        const traits = @as(u32, @intFromBool(span.italic)) | @as(u32, @intFromBool(span.bold)) << 1;
        if (traits != 0) {
            if (variants[traits] == null) variants[traits] = CTFontCreateCopyWithSymbolicTraits(font, 0, null, traits, traits);
            if (variants[traits]) |variant| CFAttributedStringSetAttribute(result, range, kCTFontAttributeName, variant);
        }
        end = span.end;
        units = start + length;
    }
    return result;
}

fn setForeground(attributed: Ref, range: Range, color: dvui.Color) !void {
    const ref = CGColorCreateGenericRGB(
        @as(f64, @floatFromInt(color.r)) / 255,
        @as(f64, @floatFromInt(color.g)) / 255,
        @as(f64, @floatFromInt(color.b)) / 255,
        1,
    ) orelse return error.TextLayoutUnavailable;
    defer CFRelease(ref);
    CFAttributedStringSetAttribute(attributed, range, kCTForegroundColorAttributeName, ref);
}

pub const Span = struct { left: f32, right: f32 };

pub fn utf16Offset(bytes: []const u8) c_long {
    var index: c_long = 0;
    var it = (std.unicode.Utf8View.init(bytes) catch return 0).iterator();
    while (it.nextCodepoint()) |point| index += if (point > 0xffff) @as(c_long, 2) else 1;
    return index;
}

fn utf8Offset(bytes: []const u8, index: c_long) usize {
    var count: c_long = 0;
    var offset: usize = 0;
    var it = (std.unicode.Utf8View.init(bytes) catch return 0).iterator();
    while (count < index) {
        const part = it.nextCodepointSlice() orelse break;
        const units: c_long = if (part.len == 4) 2 else 1;
        if (count + units > index) break;
        offset += part.len;
        count += units;
    }
    return offset;
}

test "Arabic shapes right to left and mixed-script selection keeps UTF-8 offsets" {
    try std.testing.expect(needsShaping("السَّلَام"));
    try std.testing.expect(!needsShaping("source 日本語 😀"));
    const rtl = try Line.init("سلام", 18);
    defer rtl.deinit();
    try std.testing.expect(rtl.width > 0);
    try std.testing.expect(rtl.caret(0) > rtl.caret(rtl.text.len));
    try std.testing.expectEqual(@as(usize, 0), rtl.hit(rtl.width + 5));
    try std.testing.expectEqual(rtl.text.len, rtl.hit(-5));
    const comment = try Line.source("// السَّلَام", 18);
    defer comment.deinit();
    try std.testing.expect(comment.caret(0) < comment.caret(1));
    const value = "Zig 😀: السَّلَام ١٢٣ (test)";
    const arabic_start = std.mem.indexOf(u8, value, "السَّلَام").?;
    try std.testing.expectEqual(arabic_start, utf8Offset(value, utf16Offset(value[0..arabic_start])));
    const mixed = try Line.init(value, 18);
    defer mixed.deinit();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const boxes = try mixed.boxes(arena.allocator(), 0, value.len);
    try std.testing.expect(boxes.len > 1);
    var pixels: [300 * 32]dvui.Color.PMA = undefined;
    try mixed.raster(&pixels, 300, 32, 2, 9);
    try std.testing.expect(std.mem.indexOfNone(u8, std.mem.asBytes(&pixels), &.{0}) != null);
}

test "Core Text resolves distinct Zig colors around an Arabic function name" {
    const source = "fn @\"تحية\"() u32 { return @as(u32, 1); }";
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const highlights = try syntax.spans(arena.allocator(), .zig, source);
    const line = try Line.sourceStyled(source, 18, highlights);
    defer line.deinit();

    const runs = CTLineGetGlyphRuns(line.ref);
    for (highlights) |span| {
        const start = utf16Offset(source[0..span.start]);
        const wanted = CGColorCreateGenericRGB(
            @as(f64, @floatFromInt(span.color.r)) / 255,
            @as(f64, @floatFromInt(span.color.g)) / 255,
            @as(f64, @floatFromInt(span.color.b)) / 255,
            1,
        ).?;
        defer CFRelease(wanted);
        const found = blk: {
            for (0..@intCast(CFArrayGetCount(runs))) |i| {
                const run = CFArrayGetValueAtIndex(runs, @intCast(i));
                const range = CTRunGetStringRange(run);
                if (start < range.location or start >= range.location + range.length) continue;
                const actual = CFDictionaryGetValue(CTRunGetAttributes(run), kCTForegroundColorAttributeName) orelse break :blk false;
                break :blk CFEqual(actual, wanted) != 0;
            }
            break :blk false;
        };
        try std.testing.expect(found);
    }

    highlights[0].color = theme.colors.code_type;
    const recolored = try Line.sourceStyled(source, 18, highlights);
    defer recolored.deinit();
    try std.testing.expect(line.style_key != recolored.style_key);
}

test "clicking a shaped hint returns its source boundary on a mixed Arabic row" {
    const layout = @import("inlay_layout.zig");
    const saved = "const @\"تحية\" = \"أهلًا 😀\";";
    const anchor = std.mem.indexOf(u8, saved, " = ").?;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const text = try layout.Display.create(arena.allocator(), saved, &.{
        .{ .offset = anchor, .label = ": []const u8" },
    }, true);
    const line = try Line.source(text.bytes, 18);
    defer line.deinit();
    // Measure interior glyphs. The isolate boundary itself can have two valid caret positions.
    const letters = std.mem.indexOf(u8, text.bytes, "[]const").?;
    const boxes = try line.boxes(arena.allocator(), letters, letters + "[]const".len);
    var hits: usize = 0;
    for (boxes) |box| {
        if (box.right - box.left < 1) continue;
        try std.testing.expectEqual(anchor, text.toSource(line.hit((box.left + box.right) / 2)));
        hits += 1;
    }
    try std.testing.expect(hits != 0);
}

test "Arabic string arguments stay before the next parameter hint and number" {
    const layout = @import("inlay_layout.zig");
    const source = "greet(\"أهلًا 😀\", 42);";
    const first = std.mem.indexOfScalar(u8, source, '"').?;
    const second = std.mem.indexOf(u8, source, "42").?;
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const display = try layout.Display.create(arena.allocator(), source, &.{
        .{ .offset = first, .label = "first:", .padding_right = true },
        .{ .offset = second, .label = "second:", .padding_right = true },
    }, true);
    const line = try Line.source(display.bytes, 18);
    defer line.deinit();
    const marker = std.mem.indexOf(u8, display.bytes, "second:").?;
    const hint_middle = line.caret(marker + "sec".len);
    const number_middle = line.caret(display.toDisplay(second, true) + 1);
    const string_end = std.mem.lastIndexOfScalar(u8, source, '"').?;
    const punctuation = line.caret(display.toDisplay(string_end + 1, true));
    try std.testing.expect(punctuation < hint_middle);
    try std.testing.expect(hint_middle < number_middle);
}

test "word breaking preserves Arabic words and extended graphemes" {
    const word = "مرحبا ";
    const source = word ++ "من محرر Zig";
    const first = try Line.source(word, 16);
    defer first.deinit();
    try std.testing.expectEqual(word.len, try wordBreak(source, 16, first.width + 2));
    const cluster = "👩‍💻";
    try std.testing.expectEqual(cluster.len, try wordBreak(cluster ++ "مرحبا", 16, 1));
    const identifier = "ABCDEFGHIJKLMNOPQRSTUVWXYZ";
    const stop = try wordBreak(identifier, 16, 50);
    try std.testing.expect(stop > 0 and stop < identifier.len);
}
