const std = @import("std");



pub const TimeOutClock = struct {

    pub const TimeUnit = enum {
        nanoseconds,
        microseconds,
        milliseconds,
        seconds,
    };


    const Self = @This();

    io: std.Io,
    time_start: std.Io.Timestamp,
    timeout: i96,

    pub fn init(timeout: usize, time_unit: TimeUnit, io: std.Io) Self {

        const timeout_in_ns: i96 = @intCast(TimeoutInNs(timeout, time_unit));
        const time_start = std.Io.Clock.awake.now(io);

        return Self{ .io = io, .time_start = time_start, .timeout = timeout_in_ns };

    }


    pub fn hasRemaining(self: *const Self) bool {
        return self.remaining().nanoseconds > 0;
    }


    pub fn remaining(self: *const Self) std.Io.Duration {
        const elapsed = self.time_start.untilNow(self.io, .awake);
        const left = self.timeout - elapsed.nanoseconds;

        if (left <= 0) {
            return std.Io.Duration.fromNanoseconds(0);
        }

        return std.Io.Duration.fromNanoseconds(left);
    }

    pub fn getAsTimeout(self: *const Self, time_remaining:std.Io.Duration) std.Io.Timeout {
        _=self;
        return std.Io.Timeout{ .duration = .{
            .raw = time_remaining,
            .clock = .awake,
        } };
    }

    inline fn TimeoutInNs(timeout: usize, time_unit: TimeUnit) usize {
        const timeout_ns = switch (time_unit) {
            .nanoseconds => timeout,
            .microseconds => timeout *| std.time.ns_per_us,
            .milliseconds => timeout *| std.time.ns_per_ms,
            .seconds => timeout *| std.time.ns_per_s,
        };

        return timeout_ns;
    }

};