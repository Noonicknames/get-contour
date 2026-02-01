const std = @import("std");
const alloc = @import("alloc.zig");
const parse = @import("parse.zig");

pub const DataPoints = struct {
    positions: std.ArrayList([2]f64),
    values: std.ArrayList(f64),
    pub fn init() @This() {
        return .{
            .positions = std.ArrayList([2]f64){},
            .values = std.ArrayList(f64){},
        };
    }
    pub fn import_from_reader(self: *@This(), reader: *std.io.Reader) parse.ParseDataError!void {
        var line_chunks_reader = parse.LineChunksReader.init(reader);

        line_loop: while (try line_chunks_reader.next()) |line_chunk_reader_| {
            var line_chunk_reader = line_chunk_reader_;
            var data_point: [3]f64 = undefined;
            var parsed_count: usize = 0;
            var unfinished_len: usize = 0;
            // First chunk
            if (try line_chunk_reader.next()) |chunk| {
                var split_iter = std.mem.tokenizeAny(u8, chunk, " ,");
                var last_split = split_iter.next();

                while (split_iter.peek()) |split| {
                    defer {
                        _ = split_iter.next();
                    }
                    const val = std.fmt.parseFloat(f64, last_split orelse continue :line_loop) catch {
                        continue :line_loop;
                    };

                    data_point[parsed_count] = val;
                    parsed_count += 1;

                    if (parsed_count == 3) {
                        try self.positions.append(alloc.allocator, [2]f64{ data_point[0], data_point[1] });
                        try self.values.append(alloc.allocator, data_point[2]);
                        continue :line_loop;
                    }
                    last_split = split;
                }

                // The last chunk may be unfinished.
                if (last_split) |split| {
                    if (line_chunk_reader.is_finished()) {
                        const val = std.fmt.parseFloat(f64, split) catch {
                            continue :line_loop;
                        };

                        data_point[parsed_count] = val;
                        parsed_count += 1;

                        if (parsed_count == 3) {
                            try self.positions.append(alloc.allocator, [2]f64{ data_point[0], data_point[1] });
                            try self.values.append(alloc.allocator, data_point[2]);
                        }
                        // Finished anyways
                        continue :line_loop;
                    }
                    if (split.ptr + split.len == chunk.ptr + chunk.len) {
                        unfinished_len = split.len;
                    } else {
                        const val = std.fmt.parseFloat(f64, split) catch {
                            continue :line_loop;
                        };

                        data_point[parsed_count] = val;
                        parsed_count += 1;

                        if (parsed_count == 3) {
                            try self.positions.append(alloc.allocator, [2]f64{ data_point[0], data_point[1] });
                            try self.values.append(alloc.allocator, data_point[2]);
                        }
                    }
                }
            }

            // Other chunks
            while (try line_chunk_reader.nextKeepLastN(unfinished_len)) |chunk| {
                var split_iter = std.mem.tokenizeAny(u8, chunk, " ,");
                var last_split = split_iter.next();

                while (split_iter.peek()) |split| {
                    defer {
                        _ = split_iter.next();
                    }
                    if (split.len == 0) {
                        continue;
                    }
                    const val = std.fmt.parseFloat(f64, last_split orelse continue :line_loop) catch {
                        continue :line_loop;
                    };

                    data_point[parsed_count] = val;
                    parsed_count += 1;

                    if (parsed_count == 3) {
                        continue :line_loop;
                    }
                    last_split = split;
                }

                // The last chunk may be unfinished.
                if (last_split) |split| {
                    if (line_chunk_reader.is_finished()) {
                        const val = std.fmt.parseFloat(f64, split) catch {
                            continue :line_loop;
                        };

                        data_point[parsed_count] = val;
                        parsed_count += 1;

                        if (parsed_count == 3) {
                            try self.positions.append(alloc.allocator, [2]f64{ data_point[0], data_point[1] });
                            try self.values.append(alloc.allocator, data_point[2]);
                        }
                        // Finished anyways
                        continue :line_loop;
                    }
                    if (split.ptr + split.len == chunk.ptr + chunk.len) {
                        unfinished_len = split.len;
                    } else {
                        const val = std.fmt.parseFloat(f64, split) catch {
                            continue :line_loop;
                        };

                        data_point[parsed_count] = val;
                        parsed_count += 1;

                        if (parsed_count == 3) {
                            try self.positions.append(alloc.allocator, [2]f64{ data_point[0], data_point[1] });
                            try self.values.append(alloc.allocator, data_point[2]);
                        }
                    }
                }
            }
        }
    }
    pub fn deinit(self: *@This()) void {
        self.positions.deinit(alloc.allocator);
        self.values.deinit(alloc.allocator);
    }
};
