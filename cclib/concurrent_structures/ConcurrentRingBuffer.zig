const std = @import("std");
const Atomic = std.atomic.Value;

pub fn SpscRingBuffer(comptime T:type) type{

    return struct {

        const Self = @This();

        alloc:std.mem.Allocator,
        io:std.Io,

        head:Atomic(u64) align(64) = Atomic(u64).init(0),
        head_lock:std.Io.Mutex = .init,

        tail:Atomic(u64) align(64)= Atomic(u64).init(0),
        tail_lock:std.Io.Mutex = .init,
        buffer:[]T align(64),
        size:usize,

        pub fn init(alloc:std.mem.Allocator, io:std.Io, size:usize) !Self{

            const buffer:[]T = try alloc.alloc(T, size);

            return Self{ .alloc = alloc, .io = io,  .buffer = buffer, .size = size };

        }

        pub fn deinit(self:*Self) void {

            self.alloc.free(self.buffer);

        }

        pub fn put(self:*Self, value:T) !bool {

            try self.tail_lock.lock(self.io);
            defer self.tail_lock.unlock(self.io);

            const tail_pos = self.tail.load(.monotonic) % self.size;

            if( tail_pos == self.tail.load(.acquire) % self.size){
                return false;
            }

            _=self.*;
            _=value;




        }

        pub fn poll(self:*Self) ?T{

            _=self.*;
        }

    };

}