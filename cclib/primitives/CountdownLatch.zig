const std = @import("std");
const ALL = std.math.maxInt(u32);

pub const CountdownLatch = struct {

    const Self = @This();
    counter:u32,

    pub fn init(count:u32) Self {

        return Self{.counter = count};

    }

    pub fn await(self:*Self, io:std.Io) !void {

        while(true){
            const current_count = @atomicLoad(u32, &self.counter, .acquire);

            if(current_count == 0){
                return;
            } else {
                try io.futexWait(u32, &self.counter, current_count);
            }
        }
    }

    pub fn awaitNoInterrupt(self:*Self, io:std.Io) void {

        while(true){
            const current_count = @atomicLoad(u32, &self.counter, .acquire);

            if(current_count == 0){
                return;
            } else {
                 io.futexWaitUncancelable(u32, &self.counter, current_count);
            }
        }

    }

    pub fn currentCount(self:*Self) u32{
        return @atomicLoad(u32, &self.counter, .acquire);
    }

    pub fn countdown(self:*Self, io:std.Io) void {

        while(true){
            const current_count = @atomicLoad(u32, &self.counter, .acquire);
            if(current_count == 0){
                return;
            }
            if(@cmpxchgWeak(u32, &self.counter, current_count, current_count - 1, .acq_rel, .acquire) == null){

                if(current_count == 1){
                    io.futexWake(u32, &self.counter, ALL);
                }
                return;
            }
        }
    }

};