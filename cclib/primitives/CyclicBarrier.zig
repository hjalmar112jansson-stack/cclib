const std = @import("std");
const Io = std.Io;

const ALL = std.math.maxInt(u32);

pub const BarrierError = error{BrokenBarrier} || Io.Cancelable;


pub fn CyclicBarrier(comptime function: anytype, comptime args: anytype) type {
    const has_function = @TypeOf(function) != @TypeOf(null);
    const has_args = @TypeOf(args) != @TypeOf(null);

    if (has_function != has_args) {
        @compileError("function and args must either both be null or both be provided");
    }

    const has_function_call = has_function and has_args;

    comptime {
        if (has_function_call) {
            const function_info = @typeInfo(@TypeOf(function));

            if (function_info != .@"fn") {
                @compileError("function must be a function");
            }

            const args_info = @typeInfo(@TypeOf(args));

            if (args_info != .@"struct" or !args_info.@"struct".is_tuple) {
                @compileError("args must be a tuple");
            }

            if (function_info.@"fn".params.len != args_info.@"struct".fields.len) {
                @compileError("Argument count does not match function parameters");
            }

            const return_type = function_info.@"fn".return_type orelse
                @compileError("Generic callback return types are not supported");

            if (@typeInfo(return_type) == .error_union) {
                @compileError("The barrier action must not return an error");
            }

            for (args_info.@"struct".fields, 0..) |field, i| {
                const param = function_info.@"fn".params[i];

                if (param.is_generic or param.type == null) {
                    @compileError("Generic callback parameters are not supported");
                }

                const param_type = param.type.?;
                _ = @as(param_type, @field(args, field.name));
            }
        }
    }

    return struct {
        const Self = @This();

        arrivals_count: u32 = 0,
        global_cycle_count: u32 = 0,
        barrier: u32,
        is_broken: bool = false,

        pub fn init(barrier_limit: u32) Self {

            if(barrier_limit == 0){
                barrier_limit = 1;
            }

            return Self{ .barrier = barrier_limit };
        }

        pub fn arriveAndAwait(self: *Self, io: Io) BarrierError!void {
            if (self.isBroken()){
                return error.BrokenBarrier;
            }

            const cycle = @atomicLoad(u32, &self.global_cycle_count, .acquire);

            const prev = @atomicRmw(u32, &self.arrivals_count, .Add, 1, .acq_rel);
            std.debug.assert(prev < self.barrier); // more arrivals than participants

            if (prev + 1 == self.barrier) {

                if (has_function_call) {
                   _= @call(.auto, function, args);
                }

                @atomicStore(u32, &self.arrivals_count, 0, .release);
                _ = @atomicRmw(u32, &self.global_cycle_count, .Add, 1, .acq_rel);
                io.futexWake(u32, &self.global_cycle_count, ALL);
                return;
            }

            while (@atomicLoad(u32, &self.global_cycle_count, .acquire) == cycle) {
                io.futexWait(u32, &self.global_cycle_count, cycle) catch |err| {
                    self.markBroken(io);
                    return err;
                };
            }

            if (self.isBroken()){
                return error.BrokenBarrier;
            }
        }

        pub fn isBroken(self: *Self) bool {
            return @atomicLoad(bool, &self.is_broken, .acquire);
        }

        fn markBroken(self: *Self, io: Io) void {
            if (@atomicRmw(bool, &self.is_broken, .Xchg, true, .acq_rel)) return; // already broken

            // Bump the futex word too, so a waiter that is just about to park sees a changed value
            // and doesn't miss this wake-up.
            _ = @atomicRmw(u32, &self.global_cycle_count, .Add, 1, .acq_rel);
            io.futexWake(u32, &self.global_cycle_count, ALL);
        }
    };
}