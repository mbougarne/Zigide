//! Shared Content-Length framing from the standalone Zigide protocol SDK.
const framing = @import("extension_framing");

pub const Limits = framing.Limits;
pub const Error = framing.Error;
pub const Chunk = framing.Chunk;
pub const Decoder = framing.Decoder;
pub const encode = framing.encode;
