const std = @import("std");
const Atomic = std.atomic.Value;

const ALL = std.math.maxInt(u32);

pub fn CyclicBarrier(comptime function:anytype, comptime args:anytype) type {

    const has_function_call = @TypeOf(function) != @TypeOf(null) and @TypeOf(args) != @TypeOf(null);

    comptime {

        if(has_function_call){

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

    return struct{

        const Self = @This();

        arrivals_count:u64 = 0,
        global_cycle_count:u64 = 0,
        barrier:u64,


        pub fn init(barrier_limit:u32) Self {

            return Self{ .barrier = barrier_limit };

        }

        pub fn arriveAndAwait(self:*Self, io:std.Io) !void {

            const arrival_nbr = @atomicRmw(u64, &self.arrivals_count, .Add, 1, .acq_rel);

            const observed_cycle = arrival_nbr / self.barrier;
            const local_position = (arrival_nbr+1) % self.barrier;

            var current_cycle = @atomicLoad(u64, &self.global_cycle_count, .acquire);

            while(observed_cycle >= current_cycle){

                if(local_position == 0 and observed_cycle == current_cycle){
                    _=@atomicRmw(u64, &self.global_cycle_count, .Add, 1, .acq_rel);
                    io.futexWake(u64, &self.global_cycle_count, ALL);

                    if(has_function_call){
                        @call(.auto, function, args);
                    }

                } else {
                    try io.futexWait(u64, &self.global_cycle_count, current_cycle);
                }

                current_cycle = @atomicLoad(u64, &self.global_cycle_count, .acquire);

            }
        }

    };
}





