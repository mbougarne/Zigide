const dvui = @import("dvui");

pub const Icon = enum {
    explorer,
    search,
    problems,
    error_circle,
    info,
    output,
    close,
    document,
    folder,
    folder_open,
    zig,
    json,
    markdown,
    down,
    right,
    sidebar,
    panel,
    play,
    stop,
    inspector,
    function,
    shield,
    appearance,
    check,
    settings,
    hammer,
    maximize,
    restore,
    command,
    format,
    save,
    filter,
    previous,
    next,
};

// Use the prototype's 24-unit artboard and 1.6-unit stroke at every size.
pub fn draw(rect: dvui.RectScale, icon: Icon, color: dvui.ColorOrGradient) void {
    const side = @min(rect.r.w, rect.r.h);
    if (side <= 0) return;
    const glyph: Glyph = .{
        .origin = .{ .x = rect.r.x + (rect.r.w - side) / 2, .y = rect.r.y + (rect.r.h - side) / 2 },
        .scale = side / 24,
        .color = color,
    };
    switch (icon) {
        .explorer, .document => {
            glyph.fileOutline();
            if (icon == .explorer) {
                glyph.line(&.{ .{ 9, 13 }, .{ 15, 13 } });
                glyph.line(&.{ .{ 9, 17 }, .{ 13, 17 } });
            }
        },
        .search => {
            glyph.circle(11, 11, 6.5);
            glyph.line(&.{ .{ 16, 16 }, .{ 20.5, 20.5 } });
        },
        .problems => {
            glyph.polygon(&.{ .{ 12, 3.5 }, .{ 21, 19.5 }, .{ 3, 19.5 } }, false);
            glyph.line(&.{ .{ 12, 9 }, .{ 12, 13 } });
            glyph.line(&.{ .{ 12, 16 }, .{ 12, 16.3 } });
        },
        .error_circle, .info => {
            glyph.circle(12, 12, 8.5);
            if (icon == .error_circle) {
                glyph.line(&.{ .{ 9, 9 }, .{ 15, 15 } });
                glyph.line(&.{ .{ 9, 15 }, .{ 15, 9 } });
            } else {
                glyph.line(&.{ .{ 12, 11 }, .{ 12, 16.5 } });
                glyph.line(&.{ .{ 12, 8 }, .{ 12, 8.3 } });
            }
        },
        .output => {
            glyph.line(&.{ .{ 5, 6.5 }, .{ 19, 6.5 } });
            glyph.line(&.{ .{ 5, 10.5 }, .{ 15, 10.5 } });
            glyph.line(&.{ .{ 5, 14.5 }, .{ 19, 14.5 } });
            glyph.line(&.{ .{ 5, 18.5 }, .{ 13, 18.5 } });
        },
        .close => {
            glyph.line(&.{ .{ 6.5, 6.5 }, .{ 17.5, 17.5 } });
            glyph.line(&.{ .{ 6.5, 17.5 }, .{ 17.5, 6.5 } });
        },
        .folder, .folder_open => glyph.folderOutline(icon == .folder_open),
        .zig => {
            glyph.line(&.{ .{ 6, 6.5 }, .{ 18, 6.5 }, .{ 6, 17.5 }, .{ 18, 17.5 } });
            glyph.line(&.{ .{ 3.5, 9.5 }, .{ 6, 6.5 } });
            glyph.line(&.{ .{ 18, 17.5 }, .{ 20.5, 14.5 } });
        },
        .json => {
            glyph.line(&.{ .{ 9, 4.5 }, .{ 6.5, 5.5 }, .{ 6.5, 9.5 }, .{ 4.5, 12 }, .{ 6.5, 14.5 }, .{ 6.5, 18.5 }, .{ 9, 19.5 } });
            glyph.line(&.{ .{ 15, 4.5 }, .{ 17.5, 5.5 }, .{ 17.5, 9.5 }, .{ 19.5, 12 }, .{ 17.5, 14.5 }, .{ 17.5, 18.5 }, .{ 15, 19.5 } });
        },
        .markdown => {
            glyph.roundedRect(2.5, 5.5, 19, 13, 2);
            glyph.line(&.{ .{ 6, 15 }, .{ 6, 9 }, .{ 8.5, 12 }, .{ 11, 9 }, .{ 11, 15 } });
            glyph.line(&.{ .{ 16, 9 }, .{ 16, 15 } });
            glyph.line(&.{ .{ 14, 13 }, .{ 16, 15 }, .{ 18, 13 } });
        },
        .down => glyph.line(&.{ .{ 6, 9.5 }, .{ 12, 15.5 }, .{ 18, 9.5 } }),
        .right => glyph.line(&.{ .{ 9.5, 6 }, .{ 15.5, 12 }, .{ 9.5, 18 } }),
        .sidebar, .panel, .inspector => {
            glyph.roundedRect(3, 4.5, 18, 15, 2);
            switch (icon) {
                .sidebar => glyph.line(&.{ .{ 9, 4.5 }, .{ 9, 19.5 } }),
                .panel => glyph.line(&.{ .{ 3, 14.5 }, .{ 21, 14.5 } }),
                .inspector => glyph.line(&.{ .{ 15, 4.5 }, .{ 15, 19.5 } }),
                else => unreachable,
            }
        },
        .play => glyph.polygon(&.{ .{ 8, 5.5 }, .{ 18, 12 }, .{ 8, 18.5 } }, true),
        .stop => glyph.roundedRect(6.5, 6.5, 11, 11, 1.5),
        .function => {
            glyph.line(&.{ .{ 19.5, 4.5 }, .{ 13.5, 4.5 }, .{ 9, 19.5 }, .{ 4.5, 19.5 } });
            glyph.line(&.{ .{ 7.5, 10.5 }, .{ 16.5, 10.5 } });
        },
        .shield => {
            glyph.polygon(&.{ .{ 12, 3.5 }, .{ 19, 6.5 }, .{ 19, 11.5 }, .{ 17, 17 }, .{ 12, 20.5 }, .{ 7, 17 }, .{ 5, 11.5 }, .{ 5, 6.5 } }, false);
            glyph.line(&.{ .{ 9, 12 }, .{ 11, 14 }, .{ 15, 10 } });
        },
        .appearance => {
            glyph.circle(12, 12, 4);
            for (0..8) |i| {
                const angle = @as(f32, @floatFromInt(i)) * 0.78539816;
                const x = @cos(angle);
                const y = @sin(angle);
                glyph.line(&.{ .{ 12 + 7.5 * x, 12 + 7.5 * y }, .{ 12 + 9.5 * x, 12 + 9.5 * y } });
            }
        },
        .check => glyph.line(&.{ .{ 5, 12.5 }, .{ 9.5, 17 }, .{ 19, 7.5 } }),
        .settings => {
            glyph.circle(12, 12, 3);
            glyph.circle(12, 12, 7);
            for (0..6) |i| {
                const angle = @as(f32, @floatFromInt(i)) * 1.04719755;
                const x = @sin(angle);
                const y = @cos(angle);
                glyph.line(&.{ .{ 12 + 7 * x, 12 + 7 * y }, .{ 12 + 9.2 * x, 12 + 9.2 * y } });
            }
        },
        .hammer => {
            glyph.line(&.{ .{ 13.5, 7.5 }, .{ 4.5, 16.5 }, .{ 4.5, 18.5 }, .{ 6.5, 20 }, .{ 16.5, 10.5 } });
            glyph.polygon(&.{ .{ 12, 6 }, .{ 15, 3 }, .{ 21, 9 }, .{ 18, 12 } }, false);
        },
        .maximize => {
            glyph.line(&.{ .{ 14, 4.5 }, .{ 19.5, 4.5 }, .{ 19.5, 10 } });
            glyph.line(&.{ .{ 10, 19.5 }, .{ 4.5, 19.5 }, .{ 4.5, 14 } });
            glyph.line(&.{ .{ 4.5, 19.5 }, .{ 10.5, 13.5 } });
            glyph.line(&.{ .{ 19.5, 4.5 }, .{ 13.5, 10.5 } });
        },
        .restore => {
            glyph.line(&.{ .{ 19.5, 4.5 }, .{ 13.5, 10.5 }, .{ 13.5, 5.5 } });
            glyph.line(&.{ .{ 13.5, 10.5 }, .{ 18.5, 10.5 } });
            glyph.line(&.{ .{ 4.5, 19.5 }, .{ 10.5, 13.5 }, .{ 10.5, 18.5 } });
            glyph.line(&.{ .{ 10.5, 13.5 }, .{ 5.5, 13.5 } });
        },
        .command => {
            glyph.circle(6.5, 6.5, 2.5);
            glyph.circle(17.5, 6.5, 2.5);
            glyph.circle(17.5, 17.5, 2.5);
            glyph.circle(6.5, 17.5, 2.5);
            glyph.roundedRect(9, 9, 6, 6, 0);
        },
        .format => {
            glyph.line(&.{ .{ 4, 6 }, .{ 20, 6 } });
            glyph.line(&.{ .{ 4, 10 }, .{ 14, 10 } });
            glyph.line(&.{ .{ 4, 14 }, .{ 20, 14 } });
            glyph.line(&.{ .{ 4, 18 }, .{ 14, 18 } });
        },
        .save => {
            glyph.polygon(&.{ .{ 4, 3.5 }, .{ 16.5, 3.5 }, .{ 20, 7 }, .{ 20, 20.5 }, .{ 4, 20.5 } }, false);
            glyph.line(&.{ .{ 8, 3.5 }, .{ 8, 8.5 }, .{ 15.5, 8.5 }, .{ 15.5, 3.5 } });
            glyph.line(&.{ .{ 7.5, 20.5 }, .{ 7.5, 14.5 }, .{ 16.5, 14.5 }, .{ 16.5, 20.5 } });
        },
        .filter => glyph.polygon(&.{ .{ 4, 5.5 }, .{ 20, 5.5 }, .{ 14, 13 }, .{ 14, 18 }, .{ 10, 19.5 }, .{ 10, 13 } }, false),
        .previous => {
            glyph.line(&.{ .{ 12, 19 }, .{ 12, 5 } });
            glyph.line(&.{ .{ 6, 11 }, .{ 12, 5 }, .{ 18, 11 } });
        },
        .next => {
            glyph.line(&.{ .{ 12, 5 }, .{ 12, 19 } });
            glyph.line(&.{ .{ 6, 13 }, .{ 12, 19 }, .{ 18, 13 } });
        },
    }
}

const Glyph = struct {
    origin: dvui.Point.Physical,
    scale: f32,
    color: dvui.ColorOrGradient,

    fn at(self: Glyph, p: [2]f32) dvui.Point.Physical {
        return .{ .x = self.origin.x + p[0] * self.scale, .y = self.origin.y + p[1] * self.scale };
    }

    fn stroke(self: Glyph, path: dvui.Path, closed: bool) void {
        path.stroke(.{ .color = self.color, .thickness = 1.6 * self.scale, .closed = closed, .fade = @min(1, self.scale) });
    }

    fn line(self: Glyph, points: []const [2]f32) void {
        var path: dvui.Path.Builder = .init(dvui.currentWindow().lifo());
        defer path.deinit();
        for (points) |point| path.addPoint(self.at(point));
        self.stroke(path.build(), false);
    }

    fn polygon(self: Glyph, points: []const [2]f32, solid: bool) void {
        var path: dvui.Path.Builder = .init(dvui.currentWindow().lifo());
        defer path.deinit();
        for (points) |point| path.addPoint(self.at(point));
        if (solid) path.build().fillConvex(.{ .color = self.color }) else self.stroke(path.build(), true);
    }

    fn circle(self: Glyph, x: f32, y: f32, radius: f32) void {
        var path: dvui.Path.Builder = .init(dvui.currentWindow().lifo());
        defer path.deinit();
        path.addArc(self.at(.{ x, y }), radius * self.scale, 6.2831853, 0, true);
        self.stroke(path.build(), true);
    }

    fn roundedRect(self: Glyph, x: f32, y: f32, w: f32, h: f32, radius: f32) void {
        const top = self.at(.{ x, y });
        var path: dvui.Path.Builder = .init(dvui.currentWindow().lifo());
        defer path.deinit();
        path.addRect(.{ .x = top.x, .y = top.y, .w = w * self.scale, .h = h * self.scale }, .all(radius * self.scale));
        self.stroke(path.build(), true);
    }

    fn fileOutline(self: Glyph) void {
        var path: dvui.Path.Builder = .init(dvui.currentWindow().lifo());
        defer path.deinit();
        path.addQuadBezier(self.at(.{ 7, 3 }), self.at(.{ 5, 3 }), self.at(.{ 5, 5 }));
        path.addQuadBezier(self.at(.{ 5, 19 }), self.at(.{ 5, 21 }), self.at(.{ 7, 21 }));
        path.addQuadBezier(self.at(.{ 17, 21 }), self.at(.{ 19, 21 }), self.at(.{ 19, 19 }));
        path.addPoint(self.at(.{ 19, 8 }));
        path.addPoint(self.at(.{ 14, 3 }));
        self.stroke(path.build(), true);
        self.line(&.{ .{ 14, 3 }, .{ 14, 8 }, .{ 19, 8 } });
    }

    fn folderOutline(self: Glyph, open: bool) void {
        var path: dvui.Path.Builder = .init(dvui.currentWindow().lifo());
        defer path.deinit();
        path.addQuadBezier(self.at(.{ 3.5, 7.5 }), self.at(.{ 3.5, 5.5 }), self.at(.{ 5.5, 5.5 }));
        path.addPoint(self.at(.{ 9.2, 5.5 }));
        path.addPoint(self.at(.{ 11.2, 7.5 }));
        if (open) {
            path.addQuadBezier(self.at(.{ 17.5, 7.5 }), self.at(.{ 19.5, 7.5 }), self.at(.{ 19.5, 9.5 }));
            self.stroke(path.build(), false);
            self.polygon(&.{ .{ 3.5, 17.5 }, .{ 6, 11.5 }, .{ 21, 11.5 }, .{ 18, 19.5 }, .{ 5.5, 19.5 }, .{ 3.5, 17.5 }, .{ 3.5, 7.5 } }, false);
        } else {
            path.addQuadBezier(self.at(.{ 18.5, 7.5 }), self.at(.{ 20.5, 7.5 }), self.at(.{ 20.5, 9.5 }));
            path.addQuadBezier(self.at(.{ 20.5, 17.5 }), self.at(.{ 20.5, 19.5 }), self.at(.{ 18.5, 19.5 }));
            path.addQuadBezier(self.at(.{ 5.5, 19.5 }), self.at(.{ 3.5, 19.5 }), self.at(.{ 3.5, 17.5 }));
            self.stroke(path.build(), true);
        }
    }
};
