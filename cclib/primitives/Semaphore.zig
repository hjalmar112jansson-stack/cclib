const std = @import("std");

const SUCCESSFULL_ACQUIRE:i32 = std.math.minInt(i32);
const ALL:u32 = std.math.maxInt(u32);

pub const Semaphore = struct {

    //TODO:this will be rewritten, way to messy and extensive for what the original purpose was

    const Self = @This();
    permits:i32,
    max_permits:i32,

    pub const TimeUnit = enum {
        nanoseconds,
        microseconds,
        milliseconds,
        seconds,
    };

    
    pub fn init(nbr_of_permits:u32) Self {

        const permit_count:i32 = @intCast(nbr_of_permits);

        return Self{ .permits = permit_count, .max_permits = permit_count };

    }

    pub fn acquire(self:*Self, io:std.Io) !void {

        return acquirePermits(self, io, 1);
    }

    pub fn acquirePermits(self:*Self, io:std.Io, nbr_of_permits:u32) !void {

        while(true){
            const current = attemptAcquire(self, nbr_of_permits);
            if(current == SUCCESSFULL_ACQUIRE){
                return;
            } else {
                try io.futexWait(i32, &self.permits, current);
            }
        }

    }

    pub fn acquireNoInterrupt(self:*Self, io:std.Io) void {

        return acquirePermitsNoInterrupt(self, io, 1);

    }

    pub fn acquirePermitsNoInterrupt(self:*Self, io:std.Io, nbr_of_permits:u32) void {

        while(true){
            const current = attemptAcquire(self, nbr_of_permits);

            if(current == SUCCESSFULL_ACQUIRE){
                return;
            }else {
                io.futexWaitUncancelable(i32, &self.permits, current);
            }
        }

    }

    pub fn acquireMaxWait(self:*Self, io:std.Io, max_wait_time:usize, time_unit:TimeUnit) !void {

        return acquirePermitsMaxWait(self, io, 1, max_wait_time, time_unit);

    }

    pub fn acquirePermitsMaxWait(self: *Self, io: std.Io, nbr_of_permits:u32, max_wait_time: usize, time_unit: TimeUnit) !void {
        const timeout_ns: i96 = @intCast(TimeoutInNs(max_wait_time, time_unit));
        const start = std.Io.Clock.awake.now(io);

        while (true) {
            const current = attemptAcquire(self, nbr_of_permits);
            if (current == SUCCESSFULL_ACQUIRE) {
                return;
            }

            const elapsed: i96 = start.durationTo(std.Io.Clock.awake.now(io)).nanoseconds;
            const remaining = timeout_ns - elapsed;
            if (remaining <= 0) {
                return error.TimeoutException;
            }


            try io.futexWaitTimeout(i32, &self.permits, current, .{ .duration = .{
                .raw = .fromNanoseconds(remaining),
                .clock = .awake,
            } });
        }
    }

    inline fn TimeoutInNs(max_wait:usize, time_unit:TimeUnit) usize {
        const timeout_ns = switch (time_unit) {
            .nanoseconds => max_wait,
            .microseconds => max_wait *| std.time.ns_per_us,
            .milliseconds => max_wait *| std.time.ns_per_ms,
            .seconds => max_wait *| std.time.ns_per_s,
        };

        return timeout_ns;
    }

    fn attemptAcquire(self:*Self, nbr_of_permits:u32) i32 {

        const requested_permits:i32 = @intCast(nbr_of_permits);
        while(true){
            const current = @atomicLoad(i32, &self.permits, .acquire);
            if(current - requested_permits >= 0){
                if(@cmpxchgWeak(i32, &self.permits, current, current - requested_permits, .acq_rel, .acquire) == null){
                    return SUCCESSFULL_ACQUIRE;
                }
            } else {
                return current;
            }
        }

    }



    pub fn availablePermits(self:*Self) i32 {
        return @atomicLoad(i32, &self.permits, .acquire);
    }

    pub fn maxPermits(self:*Self) i32 {
        return self.max_permits;
    }

    pub fn release(self:*Self, io:std.Io) void {
        releasePermits(self, io, 1);
    }

    pub fn releasePermits(self: *Self, io: std.Io, number_of_permits: u32) void {

        const permit_count:i32 = @intCast(number_of_permits);

        while(true){
            const current = @atomicLoad(i32, &self.permits, .acquire);

            if(@cmpxchgWeak(i32, &self.permits, current, current +| permit_count, .acq_rel, .acquire) == null){
                io.futexWake(i32, &self.permits, ALL);
                return;
            }
        }
    }

    pub fn releaseEnforceLimit(self:*Self, io:std.Io) void {

        releasePermitsEnforceLimit(self, io, 1);

    }

    pub fn releasePermitsEnforceLimit(self:*Self, io:std.Io, nbr_of_permits:u32) void  {

        const permit_count:i32 = @intCast(nbr_of_permits);

        while(true){
            const current = @atomicLoad(i32, &self.permits, .acquire);
            if(current +| permit_count > self.max_permits){
                return;
            }

            if(@cmpxchgWeak(i32, &self.permits, current, current + permit_count, .acq_rel, .acquire) == null){
                io.futexWake(i32, &self.permits, ALL);
                return;
            }
        }

    }
};