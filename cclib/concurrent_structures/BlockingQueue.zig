const std = @import("std");
const Atomic = std.atomic.Value;

const arbitrary_block_size:usize = 256;

pub fn LinkedBlockingQueue(comptime T:type) type {

    return struct {

        const Segment = struct {

            const PopResult = union(enum) {
                item: T,
                empty,
                exhausted,
            };

            backing_array:[]T,
            head:usize align(std.atomic.cache_line) = 0,
            tail:Atomic(usize) align(std.atomic.cache_line) = Atomic(usize).init(0),
            next_segment: Atomic(?*Segment) = Atomic(?*Segment).init(null),


             fn create(size:usize, alloc:std.mem.Allocator) !*Segment {

                const backing_array = try alloc.alloc(T, size);
                errdefer alloc.free(backing_array);

                const seg = try alloc.create(Segment);
                seg.* = .{ . backing_array = backing_array };

                return seg;
            }

             fn deinit(seg:*Segment, alloc:std.mem.Allocator) void {

                alloc.free(seg.backing_array);
                alloc.destroy(seg);

            }

             fn push(seg:*Segment, value:T) bool {

                const next_slot = seg.tail.load(.monotonic);

                if(next_slot == seg.backing_array.len){
                    return false;
                }

                seg.backing_array[next_slot] = value;

                seg.tail.store(next_slot + 1, .release);
                return true;
            }

             fn pop(seg:*Segment) PopResult {

                 const current_tail = seg.tail.load(.acquire);
                 const curr_head = seg.head;

                 if(curr_head == seg.backing_array.len){
                     return .exhausted;
                 }

                 if(curr_head == current_tail){
                     return .empty;
                 }

                 seg.head = curr_head + 1;

                 return .{ .item =  seg.backing_array[curr_head] };

             }


            fn peek(seg:*Segment) PopResult {

                const current_tail = seg.tail.load(.acquire);
                const curr_head = seg.head;

                if(curr_head == seg.backing_array.len){
                    return .exhausted;
                }

                if(curr_head == current_tail){
                    return .empty;
                }

                return .{ .item =  seg.backing_array[curr_head] };

            }
        };

        const Self = @This();
        const padding_size = std.atomic.cache_line - @sizeOf(.pointer) - @sizeOf(std.Io.Mutex) - @sizeOf(std.Io.Condition);

        const Producer = struct {
          tail:Atomic(*Segment),
          tail_lock: std.Io.Mutex = .init,
          not_full_signal:std.Io.Condition = .init,
          padding:[padding_size]u8 = undefined,
        };

        const Consumer = struct {
            head:Atomic(*Segment),
            head_lock: std.Io.Mutex = .init,
            not_empty_signal: std.Io.Condition = .init,
            padding:[padding_size]u8 = undefined,
        };

        alloc:std.mem.Allocator,
        io:std.Io,
        capacity:usize,
        size:Atomic(usize) = Atomic(usize).init(0),
        prod:Producer align(std.atomic.cache_line),
        cons:Consumer align(std.atomic.cache_line),

        pub fn init(size:usize, alloc:std.mem.Allocator, io:std.Io) !Self {

            const dummy_segment = try Segment.create(arbitrary_block_size, alloc);
            const producer:Producer = .{.tail = dummy_segment };
            const consumer:Consumer = .{ .head = dummy_segment };

            return Self
            { .alloc = alloc, .io = io, .capacity = size,
              .cons = consumer, .prod = producer,
            };
        }

        //appends on entry to the queue, blocks if full till the queue is no longer full
        pub fn add(self:*Self, value:T) !void {

            try self.prod.tail_lock.lock(self.io);
            var curr_size = self.size.load(.acquire);

            defer {
                self.prod.tail_lock.unlock(self.io);
                if(curr_size == 0){
                    signalNotEmpty(self);
                }
            }

            while (curr_size == self.capacity){
                try self.prod.not_full_signal.wait(self.io, &self.prod.tail_lock);
                curr_size = self.size.load(.acquire);
            }

            if(!self.prod.tail.load(.monotonic).push(value)){

                const new_segment = try Segment.create(arbitrary_block_size, self.alloc);
                _= new_segment.*.push(value);

                self.prod.tail.load(.monotonic).next_segment.store(new_segment, .release);
            }


            self.size.fetchAdd(1, .acq_rel);

        }

        //polls the queue, blocks if empty until an entry is available
        pub fn take(self:*Self) ?T {

            try self.cons.head_lock.lock(self.io);
            var curr_size = self.size.load(.acquire);

            defer {
                self.cons.head_lock.unlock(self.io);
                if(curr_size == self.capacity){
                    signalNotFull(self);
                }
            }

            while(curr_size == 0){
                try self.cons.not_empty_signal.wait(self.io, &self.cons.head_lock);
                curr_size = self.size.load(.acquire);
            }

            //no longer empty, take the current segment and pop it,
            //in our case it should not be zero for blocking take but if exhausted
            //see if it has a pointer to the next one (it should always have a next one for blocking take)
            //pop the element and return it back
            const head_result = self.cons.head.load(.monotonic).*.pop();

            switch(head_result){
                .item =>  return head_result.item,
                .exhausted => return handleExhaust(self) orelse std.debug.panic("unreachable: has no next segment", .{}) ,
                .empty => std.debug.panic("unreachable: empty from a blocking take", .{}),
            }

        }

        fn handleExhaust(self:*Self) ?T {

            const next_segment = self.cons.head.load(.monotonic).next_segment.load(.aquire);
            //move segment one step forward
            if(next_segment)|n_segment| {
                self.cons.head.store(n_segment, .monotonic);

                const result = n_segment.*.pop();

                switch(result){
                    .item => return result.item,
                    .empty => return null,
                    .exhausted => unreachable,
                }
            } else {
                return null;
            }
        }

        inline fn signalNotEmpty(self:*Self) void {
            self.cons.head_lock.lockUncancelable(self.io);
            defer self.cons.head_lock.unlock(self.io);
            self.cons.not_empty_signal.signal(self.io);
        }

        inline fn signalNotFull(self:*Self) void {
            self.prod.tail_lock.lockUncancelable(self.io);
            defer self.prod.tail_lock.unlock(self.io);
            self.prod.not_full_signal.signal(self.io);
        }
    };

}