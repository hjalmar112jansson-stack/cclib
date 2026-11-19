const std = @import("std");
const Atomic = std.atomic.Value;
const EpochHandle = @import("EpochHandle.zig").EpochHandle;

const EMPTY = -1;
const CLEANUP_DUTY_THRESHOLD = 500;

pub fn ConcurrentStack(comptime T:type) type {
    return struct {

        const Node = struct{
            value:T,
            prev:Atomic(?*Node) = Atomic(?*Node).init(null),
        };

        const Self = @This();

        threadlocal var registered = false;
        threadlocal var pop_count = 0;

        alloc:std.mem.Allocator,
        io:std.Io,
        head:Atomic(?*Node) = Atomic(?*Node).init(null),
        ebr:EpochHandle(*Node),

        pub fn init( alloc:std.mem.Allocator, io:std.Io) !Self{

            const ebr:EpochHandle(*Node) = try EpochHandle(*Node).init(alloc, io, 5000, 8);

            return Self{ .alloc = alloc, .ebr = ebr };
        }

        pub fn push(self:*Self, value:T) !void {

            ensureRegistered(self) catch return;
            self.ebr.enter();
            defer self.ebr.leave();

            const new_node = try self.alloc.create(Node);

            new_node.* = .{ .value = value };

            var curr_head = self.head.load(.acquire);

            new_node.prev.store(curr_head, .monotonic);

            while(self.head.cmpxchgWeak(curr_head, new_node, .acq_rel, .acquire) != null){

                curr_head = self.head.load(.acquire);
                new_node.prev.store(curr_head, .monotonic);

            }

        }

        pub fn pop(self:*Self) ?T{

            ensureRegistered(self) catch return null; //could be thread interrupted also so maybe not this
            self.ebr.enter();
            defer self.ebr.leave();

            var curr_head = self.head.load(.acquire);

            while(curr_head)|head| {

                const value = head.value;

                if(self.head.cmpxchgWeak(head, head.prev.load(.monotonic), .acq_rel, .acquire) == null){
                    self.ebr.retire(head) catch @panic("FATAL:OOM exception occured");
                    pop_count = pop_count + 1;

                    if(pop_count == CLEANUP_DUTY_THRESHOLD){
                        self.ebr.tryAdvance();
                        pop_count = 0;
                    }
                    return value;
                }

                curr_head = self.head.load(.acquire);
            }

            //empty stack
            return null;

        }

        inline fn ensureRegistered(self:*Self) !void {

            if(!registered){
                @branchHint(.unlikely);
                try self.ebr.register();
                registered = true;
            }
        }






    };
}