const arabic = @import("نص.zig");

pub const Locale = enum { english, arabic };

/// A small cross-file target for definition, hover, completion, and references.
pub fn welcome(locale: Locale) []const u8 {
    return switch (locale) {
        .english => "Hello from Zig 123",
        .arabic => arabic.message,
    };
}
