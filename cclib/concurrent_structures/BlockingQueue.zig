const std = @import("std");
const Atomic = std.atomic.Value;


pub fn LinkedBlockingQueue(comptime T:type) type {

    return struct {

        const Segment = struct {

            const PopResult = union(enum) {
                item: T,
                empty,
                exhausted,
            };

            backing_array:[]T,
            alloc:std.mem.Allocator,
            head:usize align(std.atomic.cache_line) = 0,
            tail:Atomic(usize) align(std.atomic.cache_line) = Atomic(usize).init(0),


             fn create(size:usize, alloc:std.mem.Allocator) !*Segment {

                const backing_array = try alloc.alloc(T, size);
                errdefer alloc.free(backing_array);

                const seg = try alloc.create(Segment);
                seg.* = .{ .alloc = alloc, . backing_array = backing_array };

                return seg;

            }

             fn deinit(seg:*Segment) void {

                seg.alloc.free(seg.backing_array);
                seg.alloc.destroy(seg);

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




    };

}