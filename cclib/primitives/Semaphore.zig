const std = @import("std");
const Timeout = @import("TimeOutClock.zig").TimeOutClock;


const SUCCESSFULL_ACQUIRE = std.math.minInt(i64);
const ALL = std.math.maxInt(u32);




pub const Semaphore = struct {

    const err = error {

     timedoutException,

    };


    const Self = @This();

    permits:u32,

    pub fn init(permits:u32) Self {

       return Self{ .permits = permits };

    }


    pub fn acquire(self:*Self, io:std.Io, nbr_of_permits:u32) !void {

        while(true){

            if(tryAcquirePermits(self, nbr_of_permits))|observed|{
                try io.futexWait(u32, &self.permits, observed);
            } else {
                return;
            }
        }
    }


    pub fn acquireNoInterrupt(self:*Self, io:std.Io, nbr_of_permits:u32) void {

        while(true){

            if(tryAcquirePermits(self, nbr_of_permits))|observed| {
                io.futexWaitUncancelable(u32, &self.permits, observed);
            } else {
                return;
            }
        }
    }


    pub fn acquireWithTimeout(self:*Self, io:std.Io, nbr_of_permits:u32, timeout:usize, time_unit:Timeout.TimeUnit) !void {

        const timeout_clock = Timeout.init(timeout, time_unit, io);

        while(true){

            if(tryAcquirePermits(self, nbr_of_permits))|observed| {

                const remaining = timeout_clock.remaining();
                
                if(remaining.nanoseconds <= 0) {
                    return err.timedoutException;
                }
                try io.futexWaitTimeout(u32, &self.permits, observed, timeout_clock.getAsTimeout(remaining));

            } else {
                return;
            }
        }
    }


    pub fn currentAvailablePermits(self:*Self) u32 {
        return @atomicLoad(u32, &self.permits, .acquire);
    }


    pub fn release(self:*Self, io:std.Io, nbr_of_permits:u32) void {

       while(true){
           const current_count = @atomicLoad(u32, &self.permits, .acquire);

           const new_count = current_count +| nbr_of_permits;

           if(@cmpxchgWeak(u32, &self.permits, current_count, new_count, .acq_rel, .acquire) == null){
               io.futexWake(u32, &self.permits, ALL); //side effect of allowing threads to acquire several permits at a time
               return;
           }
       }
    }


    ///public for testing only
     pub fn tryAcquirePermits(self:*Self, nbr_of_permits:u32) ?u32 {

        var current_count = @atomicLoad(u32, &self.permits, .acquire);

        while(@as(i64, current_count) - @as(i64, nbr_of_permits) >= 0){

            if(@cmpxchgWeak(u32, &self.permits, current_count, current_count - nbr_of_permits, .acq_rel, .acquire) == null){
                return null;
            }

            current_count = @atomicLoad(u32, &self.permits, .acquire);

        }

        return current_count;
    }

};