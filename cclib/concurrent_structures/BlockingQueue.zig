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
        const padding_size = std.atomic.cache_line - @sizeOf(*Segment) - @sizeOf(std.Io.Mutex) - @sizeOf(std.Io.Condition);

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

        //large struct, perhaps should be a create instead of init
        pub fn init(size:usize, alloc:std.mem.Allocator, io:std.Io) !Self {

            const init_segment = try Segment.create(arbitrary_block_size, alloc);
            const producer:Producer = .{.tail = init_segment };
            const consumer:Consumer = .{ .head = init_segment };

            return Self
            { .alloc = alloc, .io = io, .capacity = size,
              .cons = consumer, .prod = producer,
            };
        }

        //appends on entry to the queue, blocks if full till the queue is no longer full
        //throws an error if thread was interrupted or if OOM occurred
        pub fn add(self:*Self, value:T) !void {

            try self.prod.tail_lock.lock(self.io);
            var prev_size = self.size.load(.acquire);

            defer {
                self.prod.tail_lock.unlock(self.io);
                if(prev_size == 0){
                    signalNotEmpty(self);
                }
            }

            while (prev_size == self.capacity){
                try self.prod.not_full_signal.wait(self.io, &self.prod.tail_lock);
                prev_size = self.size.load(.acquire);
            }

            if(!self.prod.tail.load(.monotonic).push(value)){
                try handleFullSegment(self, value);
            }

            prev_size = self.size.fetchAdd(1, .acq_rel);

        }

        //polls the queue, blocks if empty until an entry is available and returns the first value T
        //throws an error if thread is interrupted or OOM occurs
        pub fn take(self:*Self) !T {

            try self.cons.head_lock.lock(self.io);
            var prev_size = self.size.load(.acquire);

            defer {
                self.cons.head_lock.unlock(self.io);
                if(prev_size == self.capacity){
                    signalNotFull(self);
                }
            }

            while(prev_size == 0){
                try self.cons.not_empty_signal.wait(self.io, &self.cons.head_lock);
                prev_size = self.size.load(.acquire);
            }

            const pop_result = self.cons.head.load(.monotonic).*.pop();
            var value:T = undefined;

            switch(pop_result){
                .item => |item|  {value = item;},
                .exhausted => {
                    value = handleExhaust(self) orelse std.debug.panic("empty or lacked the next pointer in the chain, should not occur!", .{});

                },
                .empty => std.debug.panic("was empty for a blocking take, should not occur!", .{}),
            }

            prev_size = self.size.fetchSub(1, .acq_rel);

            return value;
        }


        ///TODO: implement non blocking poll and offer --Done but not tested or benchmarked


        //tries to poll the queue, returns null if queue was empty or if thread was interrupted
        //returns the first value T otherwise
        pub fn poll(self:*Self) ?T {

            self.cons.head_lock.lock(self.io) catch return null;
            var prev_size = self.size.load(.acquire);

            defer {
                self.cons.head_lock.unlock(self.io);
                //could cause false positive when no element was polled
                //though in theory this should not occur
                if(prev_size == self.capacity){
                    signalNotFull(self);
                }
            }

            if(prev_size == 0){
                return null;
            }

            const pop_result = self.cons.head.load(.monotonic).*.pop();
            var value:?T = null;

            switch(pop_result){
                .item => |item| {value = item;},
                .exhausted =>{ value = handleExhaust(self);},
                .empty => value = null,
            }

            if(value != null){
                prev_size = self.size.fetchSub(1, .acq_rel);
            }
            return value;
        }

        //returns true if value T was added to the queue, returns false if the queue was full
        //or if the thread was interrupted/OOM occurred
        pub fn offer(self:*Self, value:T) bool {

            self.prod.tail_lock.lock(self.io) catch return false;
            var prev_size = self.size.load(.acquire);

            defer {
               self.prod.tail_lock.unlock(self.io);
                if(prev_size == 0){
                    signalNotEmpty(self);
                }
            }

            if(prev_size == self.capacity){
                return false;
            }

            if(!self.prod.tail.load(.monotonic).*.push(value)){
                handleFullSegment(self, value) catch return false;
            }

            prev_size = self.size.fetchAdd(1, .acq_rel);
            return true;
        }


        fn handleFullSegment(self:*Self, value:T) !void {

            const new_segment = try Segment.create(arbitrary_block_size, self.alloc);
            _= new_segment.*.push(value); //should never fail since it was just created and the space should always be > 0

            self.prod.tail.load(.monotonic).next_segment.store(new_segment, .release);
            self.prod.tail.store(new_segment, .monotonic);
        }

        fn handleExhaust(self:*Self) ?T {

            const current_segment = self.cons.head.load(.monotonic);
            const next_segment = current_segment.*.next_segment.load(.acquire);
            //move segment one step forward
            if(next_segment)|n_segment| {
                //store new segment as head
                self.cons.head.store(n_segment, .monotonic);
                //free the old head as we move past it
                current_segment.*.deinit(self.alloc);

                const result = n_segment.*.pop();

                switch(result){
                    .item => |item| {return item;},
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