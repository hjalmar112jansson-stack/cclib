const std = @import("std");
const Atomic = std.atomic.Value;


pub fn Arc(comptime T:type) type {

    return struct {

        const Self = @This();

        const InnerBlock = struct {

            count:Atomic(usize),
            data:T,
            alloc:std.mem.Allocator,
        };


        block:?*InnerBlock,

        pub fn init(data:T, alloc:std.mem.Allocator) !Self {

          const block  = try alloc.create(InnerBlock);

           block.* = .{ .alloc = alloc, .data = data, .count = Atomic(usize).init(1) };

            return Self{ .block = block };
        }

        pub fn clone(self:*Self) ?Self {

            if(self.block != null){
                _= self.block.*.count.fetchAdd(1, .monotonic);
                return Self{.block = self.block };
            }

            //dropped previously and no longer has a valid reference
            return null;
        }

        pub fn drop(self:*Self) void {

            const block = self.block orelse return; //already drops previously
            self.block = null;

            if(block.*.count.fetchSub(1, .acq_rel) == 1){
                const alloc = block.*.alloc;
                alloc.destroy(self.block);
            }
        }

        pub fn get(self:*Self) ?*T {

            //reference was dropped so no longer valid to access underlying data
            if(self == null){
                return null;
            }
            return &self.block.?.*.data;
        }


    };
}