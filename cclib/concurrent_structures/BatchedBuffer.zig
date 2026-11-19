const std = @import("std");
const Atomic = std.atomic.Value;
const cache_line = std.atomic.cache_line;

pub fn BatchedBuffer(comptime T:type) type {
    return struct {

        const Self = @This();


        const ProducerLine = struct {
            tail: Atomic(usize) = Atomic(usize).init(0),
            head_cache: usize = 0,
            _pad: [cache_line - 2 * @sizeOf(usize)]u8 = undefined,
        };


        const ConsumerLine = struct {
            head: Atomic(usize) = Atomic(usize).init(0),
            tail_cache: usize = 0,
            _pad: [cache_line - 2 * @sizeOf(usize)]u8 = undefined,
        };


        buffer: []T,
        mask:usize,
        alloc:std.mem.Allocator,

        producer: ProducerLine align(cache_line) = .{},
        consumer: ConsumerLine align(cache_line) = .{},


        pub fn init(size:usize, alloc:std.mem.Allocator) !Self {

            const true_capacity = try roundUpCapacity(size);

            const buffer:[]T = try alloc.alloc(T, true_capacity);

            return Self{
                .alloc = alloc,
                .mask = true_capacity - 1, .buffer = buffer
            };
        }

        pub fn deinit(self:*Self) void{

            self.alloc.free(self.buffer);

        }

        pub fn push(self:*Self, values:[]T) usize{

            const curr_tail = self.producer.tail.load(.monotonic);
            const next = (curr_tail + 1) & self.mask;

        }


        fn roundUpCapacity(requested: usize) !usize {
            if (requested <= 1){
                return 2;
            }
            return std.math.ceilPowerOfTwo(usize, requested);
        }






    };
}

