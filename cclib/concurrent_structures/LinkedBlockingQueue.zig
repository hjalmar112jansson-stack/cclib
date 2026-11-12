const std = @import("std");
const lock = @import("../primitives/ReentrantLock.zig").ReentrantLock;

pub fn LinkedBlockingQueue(comptime T: type) type {

    //TODO: this here will be rewritten

    //This structure is outdated now and usage should be for the blockingqueue

    return struct {

        const Node = struct {

            data:?T,
            next_node:?*Node,

        };

        const IllegalArgument = error {

          ArgumentTooSmall, NullArgument,

        };



        const Self = @This();

        //allocator and the IO solution provided by the caller
        alloc:std.mem.Allocator,
        io: std.Io,

        //sizes and capacity for limiting queue size
        capacity:usize,
        size:std.atomic.Value(usize) = .init(0),


        //head and tail, importantly never null
        tail:*Node,
        head:*Node,

        head_lock:std.Io.Mutex = .init,
        tail_lock:std.Io.Mutex = .init,

        is_not_empty:std.Io.Condition = .init,
        is_not_full:std.Io.Condition = .init,

        //creates a queue with max size of usize
        pub fn init(alloc:std.mem.Allocator, io:std.Io) !Self {

            return try initWithCapacity(std.math.maxInt(usize), alloc, io);

        }

        pub fn initWithCapacity(capacity:usize, alloc:std.mem.Allocator, io:std.Io) !Self {

            if(capacity < 1){
                return IllegalArgument.ArgumentTooSmall;
            }

            const dummy_node = try alloc.create(Node);

            dummy_node.* = .{.next_node = null, .data = null};

            return Self{.alloc =  alloc, .io = io, .capacity = capacity, .head = dummy_node, .tail = dummy_node};


        }

        pub fn add(self:*Self, value:T) !void {

            const new_node = try self.alloc.create(Node);
            errdefer self.alloc.destroy(new_node);

            new_node.* = .{.data = value, .next_node = null};

            try self.tail_lock.lock(self.io);
            defer self.tail_lock.unlock(self.io);

            while(self.size.load(.acquire) == self.capacity){

               try self.is_not_full.wait(self.io, &self.tail_lock);

            }

            enqueue(self, new_node);

            _= self.size.fetchAdd(1, .release);

            self.is_not_empty.signal(self.io);


        }

        //none blocking add, returns true if there was space, false if otherwise
        pub fn offer(self:*Self, value:T) !bool {

            try self.tail_lock.lock(self.io);
            defer self.tail_lock.unlock(self.io);

            if(self.size.load(.acquire) == self.capacity){
                return false;
            }

            const new_node = try self.alloc.create(Node);
            new_node.* = .{.data = value, .next_node = null};

            enqueue(self, new_node);

            _=self.size.fetchAdd(1, .release);

            self.is_not_empty.signal(self.io);

            return true;


        }


        pub fn take(self:*Self) !?T {

            try self.head_lock.lock(self.io);
            defer self.head_lock.unlock(self.io);

            while(self.size.load(.acquire) == 0){

                try self.is_not_empty.wait(self.io, &self.head_lock);

            }

            //if not 0, queue only grows from here on out because we have the head_lock, we can safely proceed with grabbing the first element
            //and lower the size by one

            const value = dequeu(self);

            _=self.size.fetchAdd(-1, .release);

            self.is_not_full.signal(self.io);

            return value;

        }


        pub fn poll(self:*Self) !?T {

            try self.head_lock.lock(self.io);
            defer self.head_lock.unlock(self.io);

            if(self.size.load(.acquire) == 0){
                return null;
            }

            //if not 0, queue can only grow from here so we proceed

            const value = dequeu(self);
            //element got popped, queue is no longer full, if it was prior
            self.is_not_full.signal(self.io);

            return value;


        }

        pub fn peek(self:*Self) !?T {

            try self.head_lock.lock(self.io);
            defer self.head_lock.unlock(self.io);

            if(self.size.load(.acquire) == 0){
                return null;
            }

            return peek_at_first(self);

        }

        pub fn peekWait(self:*Self) !?T {

            try self.head_lock.lock(self.io);
            defer self.head_lock.unlock(self.io);

            while(self.size.load(.acquire) == 0){

               try self.is_not_empty.wait(self.io, &self.head_lock);

            }

            return peek_at_first(self);


        }

        fn enqueue(self:*Self, new_node:*Node) void {

            self.tail.next_node = new_node;

            self.tail = new_node;

        }

        fn dequeu(self:*Self) ?T {

            const old_dummy = self.head;

            const first_real_Node = self.head.next_node orelse return null;  //in a blocking poll/take this is assumed to never be null

            const value = first_real_Node.*.data;

            self.head = first_real_Node;

            self.alloc.destroy(old_dummy);

            return value;


        }

        fn peek_at_first(self:*Self) ?T {

            const first_real_node = self.head.next_node orelse return null;

            return first_real_node.*.data;

        }


    };

}