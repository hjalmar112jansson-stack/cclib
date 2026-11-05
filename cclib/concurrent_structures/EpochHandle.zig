const std = @import("std");
const Atomic = std.atomic.Value;

pub fn EpochHandle(comptime T:type) type {

    //TODO:working but again in need of some tweaks and better handling regarding OOM errors, currently very lacking in that regard!

    comptime {
        if (@typeInfo(T) != .pointer) {
            @compileError("EpochManager T must be a pointer type");
        }

        const Pointee = std.meta.Child(T);

        if (@hasDecl(Pointee, "deinit")) {
            const deinit_type = @TypeOf(Pointee.deinit);

            if (deinit_type != fn (*Pointee) void) {
                @compileError(
                    "T.deinit must have signature: fn (self: *T) void"
                );
            }
        }
    }

    return struct {

        const err = error {

        yetToEnterException, indexOutOfBoundsException,

        };

        const Self = @This();

        const NOT_ACTIVE = std.math.maxInt(usize);
        const EPOCH_MOD:usize = 3;
        const FREE_EPOCH_THRESHOLD = 2;

        const Buffer = struct {

            buffer_array:[]T = undefined,
            element_count:usize = 0,
        };

        const ThreadInstance = struct {
            thread_epoch:Atomic(usize) = Atomic(usize).init(NOT_ACTIVE),
            global_buffer_cell:*Cell = undefined,
            buffers:[3]Buffer = undefined,

        };

        const Node = struct {
            buffer:Buffer,
            next_node: ?*Node = null,

        };

        const CellHead = struct {

            head:Atomic(?*Node) align(64) = Atomic(?*Node).init(null),

        };

        const Cell = struct {

            heads:[3]CellHead = .{ .{}, .{}, .{} },

            pub fn init() Cell {

                return .{};

            }


            pub fn append(cell:*Cell, alloc:std.mem.Allocator, buffer:Buffer, index:usize) !void {

                if(index >= cell.heads.len){

                    return err.indexOutOfBoundsException;
                }

                const new_node = try alloc.create(Node);

                new_node.* = .{ .buffer = buffer };

                const cell_head = &cell.heads[index];

                while(true){

                    const curr_head = cell_head.*.head.load(.acquire);

                    new_node.*.next_node = curr_head;

                    if(cell_head.*.head.cmpxchgWeak(curr_head, new_node, .acq_rel, .acquire) == null){

                        return;
                    }

                }


            }


            pub fn stealHead(cell:*Cell, index:usize) ?*Node {

                const cell_head = &cell.heads[index];

                while(true){

                    const curr_head = cell_head.*.head.load(.acquire);

                    if(cell_head.*.head.cmpxchgWeak(curr_head, null, .acq_rel, .acquire) == null){
                        return curr_head;
                    }

                }

            }

        };


        threadlocal var thread_instance:ThreadInstance = .{};

        alloc:std.mem.Allocator,
        io:std.Io,

        global_epoch:Atomic(usize) = Atomic(usize).init(0),

        global_buffer:[]Cell,

        cell_size:usize,
        buffer_size:usize,

        global_register:std.AutoHashMap(std.Thread.Id, *ThreadInstance),
        register_lock:std.Io.Mutex = .init,

        advancement_lock:std.Io.Mutex = .init,

        pub fn init(alloc:std.mem.Allocator, io:std.Io, buffer_size:usize, cell_size:usize) !Self {

            const global_buffer:[]Cell = try alloc.alloc(Cell, cell_size);

            for(0..global_buffer.len)|i| {

                global_buffer[i] = Cell.init();

            }

            const global_register = std.AutoHashMap(std.Thread.Id, *ThreadInstance).init(alloc);

            return Self{
                .alloc = alloc, .io = io, .global_buffer = global_buffer,
                .global_register = global_register,
                .buffer_size = buffer_size,
                .cell_size = cell_size };

        }


        pub fn deinit(self:*Self) void {

            self.global_register.deinit();

            for(self.global_buffer)|*buffer_cell| {

                for(0..buffer_cell.*.heads.len)|i|{

                    const node_head = buffer_cell.*.stealHead(i);

                    if(node_head)|head| {

                        freeLinkedList(self, head);

                    }

                }

            }

            self.alloc.free(self.global_buffer);

        }

        //should be okay now
        pub fn register(self:*Self) !void {

            try self.register_lock.lock(self.io);

            if(self.global_register.contains(std.Thread.getCurrentId())){
                self.register_lock.unlock(self.io);
                return;
            }

            try self.global_register.put(std.Thread.getCurrentId(), &thread_instance);
            self.register_lock.unlock(self.io);

            var allocated_count:usize = 0;

            errdefer {

                for(0..allocated_count)|i| {

                    self.alloc.free(thread_instance.buffers[i].buffer_array);

                }

                self.register_lock.lockUncancelable(self.io);
                _= self.global_register.remove(std.Thread.getCurrentId());
                self.register_lock.unlock(self.io);

                thread_instance = .{};

            }

            for(0..thread_instance.buffers.len)|i| {

                const array:[]T = try self.alloc.alloc(T, self.buffer_size);

                const buffer:Buffer = .{ .buffer_array = array };

                thread_instance.buffers[i] = buffer;

                allocated_count += 1;

            }

            thread_instance.global_buffer_cell = &self.global_buffer[std.Thread.getCurrentId() % self.cell_size];


        }


        pub fn deregister(self:*Self) !void {

            try self.register_lock.lock(self.io);
            const was_registered = self.global_register.remove(std.Thread.getCurrentId());
            self.register_lock.unlock(self.io);

            if(!was_registered){
                return;
            }

            for(0..thread_instance.buffers.len)|i| {

                if(thread_instance.buffers[i].element_count > 0){
                    try thread_instance.global_buffer_cell.*.append(self.alloc, thread_instance.buffers[i], i);
                } else {
                    self.alloc.free(thread_instance.buffers[i].buffer_array);
                }

            }

        }


        pub fn enter(self:*Self) void {

            const curr_global_epoch = self.global_epoch.load(.acquire);
            thread_instance.thread_epoch.store(curr_global_epoch, .release);

        }


        pub fn leave(self:*Self) void {
            _= self;

            thread_instance.thread_epoch.store(NOT_ACTIVE, .release);
        }


        pub fn retire(self:*Self, value:T) !void {

            const curr_thread_epoch = thread_instance.thread_epoch.load(.monotonic);

            if(curr_thread_epoch == NOT_ACTIVE){
                return err.yetToEnterException;
            }

            const index = curr_thread_epoch % EPOCH_MOD;

            var curr_element_count = thread_instance.buffers[index].element_count;

            if(curr_element_count == self.buffer_size){

                try thread_instance.global_buffer_cell.*.append(self.alloc,
                    thread_instance.buffers[index], index);

                const new_buffer_array:[]T = try self.alloc.alloc(T, self.buffer_size);
                const new_buffer:Buffer = .{ .buffer_array = new_buffer_array };

                thread_instance.buffers[index] = new_buffer;

                curr_element_count = new_buffer.element_count;

            }

            thread_instance.buffers[index].buffer_array[curr_element_count] = value;
            thread_instance.buffers[index].element_count += 1;

        }


        pub fn tryAdvance(self:*Self) void {

            self.advancement_lock.lockUncancelable(self.io);
            defer self.advancement_lock.unlock(self.io);

            const current_global_epoch = self.global_epoch.load(.monotonic);

            if(canAdvance(self, current_global_epoch) catch false){

                const next_global_epoch = current_global_epoch + 1;

                self.global_epoch.store(next_global_epoch, .release);

                if(next_global_epoch >= FREE_EPOCH_THRESHOLD){

                    const prior_global_epoch = current_global_epoch - 1;

                    freeFromGlobalBuffer(self, prior_global_epoch % EPOCH_MOD);

                }

            }

        }


        fn canAdvance(self:*Self, curr_global_epoch:usize) !bool {

            try self.register_lock.lock(self.io);
            defer self.register_lock.unlock(self.io);

            var iterator = self.global_register.iterator();

            while(iterator.next())|thread_ins| {

                const curr_thread_ins = thread_ins.value_ptr.*;

                const thread_epoch = curr_thread_ins.*.thread_epoch.load(.acquire);

                if(thread_epoch != curr_global_epoch and thread_epoch != NOT_ACTIVE){
                    return false;
                }

            }
            return true;

        }


        fn freeFromGlobalBuffer(self:*Self, free_index:usize) void {

            for(self.global_buffer)|*curr_cell| {

                const node_head = curr_cell.*.stealHead(free_index);

                if(node_head)|head| {

                    freeLinkedList(self, head);

                }

            }

        }


        fn freeLinkedList(self:*Self, head_node:*Node) void {

            var curr_node:?*Node = head_node;

            while(curr_node)|node| {

                const buffer_to_free = node.buffer;

                curr_node = node.next_node;

                for(0..buffer_to_free.element_count)|i| {

                    freeValue(self, buffer_to_free.buffer_array[i]);

                }

                self.alloc.free(buffer_to_free.buffer_array);
                self.alloc.destroy(node);
            }

        }


        fn freeValue(self:*Self, value:T) void {

            const pointee = std.meta.Child(T);

            if(@hasDecl(pointee, "deinit")){
                value.deinit();
            }

            self.alloc.destroy(value);
        }



    };

}