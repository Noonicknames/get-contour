const std = @import("std");
const alloc = @import("alloc.zig");

pub const ParseDataError = error{
    ReadFailed,
} || std.fs.File.ReadError || std.mem.Allocator.Error;

pub const LineChunkReaderStatus = enum {
    initial,
    pending,
    finished,
};

pub const LineChunkReader = struct {
    reader: *LineChunksReader,
    status: LineChunkReaderStatus = .initial,
    pub fn next(self: *@This()) error{ReadFailed}!?[]u8 {
        const reader = self.reader.reader;

        // Toss from previous buffer or return early.
        switch (self.status) {
            .initial => {},
            .pending => reader.tossBuffered(),
            .finished => return null,
        }

        // Fill buffer if empty.
        if (reader.bufferedLen() == 0) {
            reader.fillMore() catch |err| {
                switch (err) {
                    error.EndOfStream => {
                        // We can return early, the buffer is empty anyways.
                        self.reader.provideFinished();
                        self.*.status = .finished;
                        return null;
                    },
                    else => |e| return e,
                }
            };
        }

        // Check for newline characters.
        const newline_idx_q = for (reader.buffered(), 0..) |c, idx| {
            if (c == '\n') {
                break idx;
            }
        } else null;

        if (newline_idx_q) |newline_idx| {
            self.status = .finished;
            self.reader.provideKnownNewLine(newline_idx);
            return reader.buffered()[0..newline_idx];
        } else {
            self.status = .pending;
            return reader.buffered();
        }
    }
    // Next, but keep the last n from the previous chunk.
    // Asserts that the previous chunk contained at least n items.
    pub fn nextKeepLastN(self: *@This(), n: usize) error{ReadFailed}!?[]u8 {
        const reader = self.reader.reader;

        // Toss from previous buffer or return early.
        switch (self.status) {
            .initial => {
                std.debug.assert(n == 0);
            },
            .pending => reader.toss(reader.bufferedLen() - n),
            .finished => return null,
        }

        // Fill buffer if only length n.
        if (reader.bufferedLen() == n) {
            reader.fillMore() catch |err| {
                switch (err) {
                    error.EndOfStream => {
                        self.reader.provideFinished();
                        self.status = .finished;
                        return reader.buffered();
                    },
                    else => |e| return e,
                }
            };
        }

        // Check for newline characters.
        const newline_idx_q = for (reader.buffered(), 0..) |c, idx| {
            if (c == '\n') {
                break idx;
            }
        } else null;

        if (newline_idx_q) |newline_idx| {
            self.status = .finished;
            return reader.buffered()[0..newline_idx];
        } else {
            self.status = .pending;
            return reader.buffered();
        }
    }
    /// Whether any new chunks will be returned.
    ///
    /// Even if this returns true, .finish should still be called to toss buffers.
    fn is_finished(self: *const @This()) bool {
        return self.status == .finished;
    }
};

const LineChunksReaderStatus = union(enum) {
    initial,
    pending,
    pending_known_next: usize,
    finished,
};

pub const LineChunksReader = struct {
    reader: *std.io.Reader,
    status: LineChunksReaderStatus = .initial,
    pub fn init(reader: *std.io.Reader) @This() {
        return .{
            .reader = reader,
        };
    }

    /// # Note
    /// You must call .finish() if this method was successful.
    pub fn next(self: *@This()) error{ReadFailed}!?LineChunkReader {
        switch (self.status) {
            .initial => return .{
                .reader = self,
            },
            .pending, .pending_known_next => {
                try self.fastForwardLine();
                return .{
                    .reader = self,
                };
            },
            .finished => return null,
        }
        if (self.finished) {
            return null;
        } else {
            // Start at the start.
            return .{
                .reader = self,
            };
        }
    }

    fn provideFinished(self: *@This()) void {
        self.status = .finished;
    }

    fn provideKnownNewLine(self: *@This(), newline_pos: usize) void {
        self.status = .{ .pending_known_next = newline_pos + 1 };
    }

    /// Place reader at the start of the next line.
    fn fastForwardLine(self: *@This()) error{ReadFailed}!void {
        if (self.status == .finished) {
            return {};
        }

        switch (self.status) {
            .finished => return {},
            .pending_known_next => |next_idx| {
                self.reader.toss(next_idx);
                self.status = .pending;
                return {};
            },
            else => {},
        }

        const reader = self.reader;
        var idx: usize = undefined;

        find_newline: {
            var read_buffer: []u8 = reader.buffered();
            for (read_buffer, 0..) |c, idx_| {
                if (c == '\n') {
                    idx = idx_;
                    break :find_newline;
                }
            }

            while (true) {
                reader.tossBuffered();
                reader.fillMore() catch |err| {
                    switch (err) {
                        error.EndOfStream => {
                            self.status = .finished;
                            return {};
                        },
                        else => |e| return e,
                    }
                };
                read_buffer = reader.buffered();

                for (read_buffer, 0..) |c, idx_| {
                    if (c == '\n') {
                        idx = idx_;
                        break :find_newline;
                    }
                }
            }
        }
        reader.toss(idx + 1);
    }
};

pub const DataPoints = struct {
    positions: std.array_list.Managed([2]f64),
    values: std.array_list.Managed(f64),
    pub fn init() @This() {
        return .{
            .positions = std.array_list.Managed([2]f64).init(alloc.allocator),
            .values = std.array_list.Managed(f64).init(alloc.allocator),
        };
    }
    pub fn deinit(self: @This()) void {
        self.positions.deinit();
        self.values.deinit();
    }
};

pub fn parse_data_points(reader: *std.io.Reader) ParseDataError!DataPoints {
    var result = DataPoints.init();
    var line_chunks_reader = LineChunksReader.init(reader);

    line_loop: while (try line_chunks_reader.next()) |line_chunk_reader_| {
        var line_chunk_reader = line_chunk_reader_;
        var data_point: [3]f64 = undefined;
        var parsed_count: usize = 0;
        var unfinished_len: usize = 0;
        // First chunk
        if (try line_chunk_reader.next()) |chunk| {
            var split_iter = std.mem.splitScalar(u8, chunk, ' ');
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
                    try result.positions.append([2]f64{ data_point[0], data_point[1] });
                    try result.values.append(data_point[2]);
                    continue :line_loop;
                }
                last_split = split;
            }

            // The last chunk may be unfinished.
            if (line_chunk_reader.is_finished()) {
                const val = std.fmt.parseFloat(f64, last_split orelse continue :line_loop) catch {
                    continue :line_loop;
                };

                data_point[parsed_count] = val;
                parsed_count += 1;

                if (parsed_count == 3) {
                    try result.positions.append([2]f64{ data_point[0], data_point[1] });
                    try result.values.append(data_point[2]);
                }
                // This is finished anyways
                continue :line_loop;
            } else if (last_split) |split| {
                unfinished_len = split.len;
            }
        }

        // Other chunks
        while (try line_chunk_reader.nextKeepLastN(unfinished_len)) |chunk| {
            var split_iter = std.mem.splitScalar(u8, chunk, ' ');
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
                    continue :line_loop;
                }
                last_split = split;
            }

            // The last may be unfinished.
            if (line_chunk_reader.is_finished()) {
                const val = std.fmt.parseFloat(f64, last_split orelse continue :line_loop) catch {
                    continue :line_loop;
                };

                data_point[parsed_count] = val;
                parsed_count += 1;

                if (parsed_count == 3) {
                    try result.positions.append([2]f64{ data_point[0], data_point[1] });
                    try result.values.append(data_point[2]);
                }
                // This is finished anyways
                continue :line_loop;
            } else if (split_iter.peek()) |split| {
                unfinished_len = split.len;
            }
        }
    }

    return result;
}
