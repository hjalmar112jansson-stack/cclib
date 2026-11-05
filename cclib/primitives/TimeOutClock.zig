const std = @import("std");

pub const TimeOutClock = struct {

    pub const TimeUnit = enum {
        nanoseconds,
        microseconds,
        milliseconds,
        seconds,
    };

    const Self = @This();

    time_start:std.Io.Timestamp,
    timeout:i96,

    pub fn init(timeout:usize, time_unit:TimeUnit, io:std.Io) Self{

        const timeout_in_ns:i96 = @intCast(TimeoutInNs(timeout, time_unit));
        const time_start = std.Io.Clock.awake.now(io);

        return Self{ .time_start = time_start, .timeout = timeout_in_ns };

    }



    inline fn TimeoutInNs(timeout:usize, time_unit:TimeUnit) usize {
        const timeout_ns = switch (time_unit) {
            .nanoseconds => timeout,
            .microseconds => timeout *| std.time.ns_per_us,
            .milliseconds => timeout *| std.time.ns_per_ms,
            .seconds => timeout *| std.time.ns_per_s,
        };

        return timeout_ns;
    }


};