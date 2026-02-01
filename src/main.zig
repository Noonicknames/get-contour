const std = @import("std");
const get_contour = @import("get_contour");

pub fn main() !void {
    var args = std.process.args();
    var config = get_contour.GetContourConfig{};

    // get-contour source-file output-file

    var positional_arg_counter: usize = 0;

    // This should just be the executable name
    _ = args.next();

    while (args.next()) |arg_c_str| {
        const arg = arg_c_str[0..arg_c_str.len];
        if (std.mem.eql(u8, arg, "help") or std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            std.debug.print(@embedFile("help_message.txt"), .{});
            return;
        }
        if (std.mem.eql(u8, arg, "helpformat") or std.mem.eql(u8, arg, "--helpformat") or std.mem.eql(u8, arg, "-hf")) {
            std.debug.print(@embedFile("helpformat_message.txt"), .{});
            return;
        }

        switch (positional_arg_counter) {
            0 => {
                if (std.mem.eql(u8, arg, "stdin")) {
                    config.source = .stdin;
                } else {
                    config.source = .{ .file = arg };
                }
            },
            1 => {
                if (std.mem.eql(u8, arg, "stdout")) {
                    config.output = .stdout;
                } else {
                    config.output = .{ .file = arg };
                }
            },
            else => {
                return get_contour.GetContourError.TooManyArguments;
            },
        }
        positional_arg_counter += 1;
    }

    try get_contour.run(config);
}
