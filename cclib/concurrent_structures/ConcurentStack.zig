const std = @import("std");
const Atomic = std.atomic.Value;

const EMPTY = -1;

pub fn ConcurrentStack(comptime T:type) type {
    return struct {

        const Self = @This();

        stack:[]T,
        stack_pointer:Atomic(i64) = Atomic(i64).init(EMPTY),




    };
}