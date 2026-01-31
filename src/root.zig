const std = @import("std");

pub const alloc = @import("alloc.zig");
pub const parse = @import("parse.zig");
pub const triangle = @cImport({
    @cDefine("TRILIBRARY", "1");
    @cDefine("REAL", "double");
    @cInclude("triangle.h");
});
