const std = @import("std");
const Atomic = std.atomic.Value;
const cache_line = std.atomic.cache_line;

//small note, it can be seen that tail_cache and head as well as head_cache and tail sits on the same cache line, a case of "true sharing".
//these values belong to the same thread thus packing them on the same cache line ensures they are loaded in a single fetch instruction
//packing them outside the aligned structs would require the cpu to fetch multiple cache lines for two small (8 byte) values

pub fn SpscRingBuffer(comptime T:type) type{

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

        pub fn init(capacity:usize, alloc:std.mem.Allocator) !Self {

            const true_capacity = try roundUpCapacity(capacity);

            const buffer:[]T = try alloc.alloc(T, true_capacity);

            return Self{ .buffer = buffer, .alloc = alloc, .mask = true_capacity - 1 };

        }

        pub fn deinit(self:*Self) void{

            self.alloc.free(self.buffer);

        }

        pub fn push(self:*Self, value:T) bool {

            const curr_tail = self.producer.tail.load(.monotonic);
            const next = (curr_tail + 1) & self.mask;

            if(next == self.producer.head_cache){

                self.producer.head_cache = self.consumer.head.load(.acquire);
                //was truly full
                if(next == self.producer.head_cache){
                    return false;
                }

            }

            self.buffer[curr_tail] = value;
            self.producer.tail.store(next, .release);
            return true;

        }

        pub fn pop(self:*Self) ?T {

            const curr_head = self.consumer.head.load(.monotonic);

            if(curr_head == self.consumer.tail_cache){
                self.consumer.tail_cache = self.producer.tail.load(.acquire);

                //was truly empty
                if(curr_head == self.consumer.tail_cache){
                    return null;
                }
            }

            const value = self.buffer[curr_head];
            self.consumer.head.store((curr_head + 1) & self.mask, .release);
            return value;
        }


         fn roundUpCapacity(requested: usize) !usize {
            if (requested <= 1){
                return 2;
            }
            return std.math.ceilPowerOfTwo(usize, requested);
        }
    };

}