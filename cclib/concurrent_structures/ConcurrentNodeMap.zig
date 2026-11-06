const std = @import("std");
const ebr = @import("EpochHandle.zig").EpochHandle;
const Atomic = std.atomic.Value;


const err = error {
OverflowException, TooSmallArgumentException,

};


//could also need a minor rewrite

pub fn ConcurrentNodeMap(comptime K:type, comptime V:type, comptime Context:type) type {

    comptime {
        if (!@hasDecl(Context, "hash")) {
            @compileError("Context must provide a function called 'hash'");
        }

        if (!@hasDecl(Context, "equals")) {
            @compileError("Context must provide a function called 'equals'");
        }

        const hash_info = @typeInfo(@TypeOf(Context.hash)).@"fn";
        const equals_info = @typeInfo(@TypeOf(Context.equals)).@"fn";

        if (hash_info.params.len != 1) {
            @compileError("Context.hash must take exactly one parameter");
        }

        if (hash_info.params[0].type != K) {
            @compileError("Context.hash must take K as its parameter");
        }

        if (hash_info.return_type != u64) {
            @compileError("Context.hash must return u64");
        }

        if (equals_info.params.len != 2) {
            @compileError("Context.equals must take exactly two parameters");
        }

        if (equals_info.params[0].type != K or
            equals_info.params[1].type != K)
            {
                @compileError("Context.equals must take (K, K)");
            }

        if (equals_info.return_type != bool) {
            @compileError("Context.equals must return bool");
        }
    }

    return struct {

        const Self = @This();

        const Entry = struct {

            key:K,
            value:V,

        };

        const Node = struct {

            entry:Entry,
            next_node:Atomic(?*Node) = Atomic(?*Node).init(null),

        };

        const Bucket= struct {
            bucket_lock: std.Io.Mutex  = .init,
            first_node: Atomic(?*Node) align(64) = Atomic(?*Node).init(null),
        } ;

        const OperationType = enum {

            no_op, replace, insert, delete

        };

        const OpState = packed struct(u2){

            new_value_is_null:bool,
            old_value_is_null:bool,

        };

        const TraverseResult = struct {

            prior_node:?*Node,
            current_node:?*Node,
            next_node:?*Node,

        };

        const Iterator = struct {

            map:*Self,
            bucket_index:u64 = 0,
            current_node:?*Node = null,
            has_next:bool = true,
            nbr_of_buckets:u64,

            pub fn init(map:*Self) !Iterator {

                try map.ensureIsRegisted();

                return Iterator{ .map = map, .nbr_of_buckets = map.nbr_of_buckets };

            }

            pub fn next(iter:*Iterator) ?Entry {

                if(!iter.has_next){
                    return null;
                }

                var entry:?Entry = null;

                if(iter.current_node)|curr_node| {

                    entry = curr_node.*.entry;

                    iter.current_node = curr_node.*.next_node.load(.monotonic);
                    
                } else {

                    iter.map.epoch_handler.enter();

                    iter.current_node = fetchNext(iter);

                    if(iter.current_node)|curr_node| {

                        entry = curr_node.*.entry;

                        iter.current_node = curr_node.*.next_node.load(.monotonic);

                    }

                }

                if(iter.current_node == null){

                    iter.map.epoch_handler.leave();

                    if(iter.bucket_index == iter.nbr_of_buckets){
                        iter.has_next = false;
                    }

                }

                return entry;

            }

            //return the next node, or null if we dont have any more buckets to iterate over
            pub fn fetchNext(iter:*Iterator) ?*Node {

                while(iter.bucket_index < iter.nbr_of_buckets){
                    
                    const next_head_node = iter.map.buckets[iter.bucket_index].first_node.load(.monotonic);
                    iter.bucket_index += 1;

                    if(next_head_node != null){
                        return next_head_node;
                    }

                }

                return null;

                }

        };

        threadlocal var registered:bool = false;

        alloc:std.mem.Allocator,
        io:std.Io,

        buckets:[]Bucket,
        nbr_of_buckets:u64,

        epoch_handler:ebr(*Node),

        running_ebr:Atomic(bool) = Atomic(bool).init(false),
        thread_handle:std.Thread = undefined,



        pub fn init(alloc:std.mem.Allocator, io:std.Io, num_buckets:u64) !Self {

            if(num_buckets < 1){

                return err.TooSmallArgumentException;

            }
            const buckets:[]Bucket = try alloc.alloc(Bucket, num_buckets);

            for(buckets)|*bucket| {

                bucket.* = .{};

            }
            const epoch_handler = try ebr(*Node).init(alloc, io, 8000, 8);

            return Self{ .alloc = alloc, .io = io, .buckets = buckets,
                .nbr_of_buckets = num_buckets, .epoch_handler = epoch_handler };

        }

        pub fn deinit(self:*Self) void {

            for(self.buckets)|*bucket| {

                freeBucketList(self, bucket);

            }

            self.alloc.free(self.buckets);
            self.epoch_handler.deinit();

        }

        pub fn startEbr(self:*Self, interval_time_micro:i64) !void {

            self.running_ebr.store(true, .release);

            self.thread_handle = try std.Thread.spawn(
                .{},
                runEbr,
                .{ self, interval_time_micro },
            );
        }


        fn runEbr(self:*Self, interval_time_micro:i64) !void {

            while (self.running_ebr.load(.acquire)) {

                self.epoch_handler.tryAdvance();

                try self.io.sleep(
                    .fromMicroseconds(interval_time_micro),
                    .awake,
                );
            }
        }

        pub fn stopEbr(self:*Self) void {

            self.running_ebr.store(false, .release);

            self.thread_handle.join();
        }


        pub fn advanceEpoch(self:*Self) void {

            self.epoch_handler.tryAdvance();

        }

        pub fn get(self:*Self, key:K) ?V {

            ensureIsRegisted(self) catch return null;

            self.epoch_handler.enter();
            defer self.epoch_handler.leave();

            const bucket = getBucket(self, key);

            return probeForValue(key, bucket);

        }

        pub fn put(self:*Self, key:K, value:V) !void {

            try ensureIsRegisted(self);

            self.epoch_handler.enter();
            defer self.epoch_handler.leave();

            const bucket = getBucket(self, key);

            try bucket.*.bucket_lock.lock(self.io);
            defer bucket.*.bucket_lock.unlock(self.io);

            try putNoCondition(self, bucket, key, value);
        }


        pub fn putIfAbsent(self:*Self, key:K, value:V) !bool {

            try ensureIsRegisted(self);

            self.epoch_handler.enter();
            defer self.epoch_handler.leave();

            const bucket = getBucket(self, key);

            if(isPresent(key, bucket)){
                return false;
            }

            try bucket.*.bucket_lock.lock(self.io);
            defer bucket.*.bucket_lock.unlock(self.io);

            if(isPresent(key, bucket)){
                return false;
            }

            try insert(self, bucket, key, value);
            return true;

        }


        pub fn remove(self:*Self, key:K) !bool {

            try ensureIsRegisted(self);

            self.epoch_handler.enter();
            defer self.epoch_handler.leave();

            const bucket = getBucket(self, key);

            if(!isPresent(key, bucket)){
                return false;
            }

            try bucket.*.bucket_lock.lock(self.io);
            defer bucket.*.bucket_lock.unlock(self.io);

            return try unlink(self, bucket, key);

        }


        pub fn replaceIfPresent(self:*Self, key:K, new_value:V) !bool {

            try ensureIsRegisted(self);

            self.epoch_handler.enter();
            defer self.epoch_handler.leave();

            const bucket = getBucket(self, key);

            if(!isPresent(key, bucket)){
                return false;
            }

            try bucket.*.bucket_lock.lock(self.io);
            defer bucket.*.bucket_lock.unlock(self.io);

            return replace(self, bucket, key, new_value);

        }

        //returns true only if the value changed and differed from the equal comparison
        pub fn compute(self:*Self, key:K, comp_function:*const fn(K, ?V)?V, equal:*const fn(?V,?V) bool) !bool {

            try ensureIsRegisted(self);

            self.epoch_handler.enter();
            defer self.epoch_handler.leave();

            const bucket = getBucket(self, key);

            try bucket.*.bucket_lock.lock(self.io);
            defer bucket.*.bucket_lock.unlock(self.io);

            const old_value = probeForValue(key, bucket);
            const new_value = comp_function(key, old_value);

            if(equal(old_value, new_value)){
                return false;
            }

             return try performOperation(self, key, old_value, new_value, bucket);

        }

        pub fn computeIfPresent(self:*Self, key:K,  comp_function:*const fn(K, ?V)?V, equal:*const fn(?V,?V) bool) !bool {

            return computeWithCondition(self, key, comp_function, equal, true);

        }

        pub fn computeIfAbsent(self:*Self, key:K,  comp_function:*const fn(K, ?V)?V, equal:*const fn(?V,?V) bool) !bool {

            return computeWithCondition(self, key, comp_function, equal, false);

        }

        pub fn iterator (self:*Self) !Iterator {

            return try Iterator.init(self);

        }

         fn computeWithCondition(self:*Self, key:K, comp_function:*const fn(K, ?V)?V, equal:*const fn(?V,?V) bool, wants_present:bool) !bool {

            try ensureIsRegisted(self);

            self.epoch_handler.enter();
            defer self.epoch_handler.leave();


            const bucket = getBucket(self, key);

            if(isPresent(key, bucket) != wants_present){
                return false;
            }

            try bucket.*.bucket_lock.lock(self.io);
            defer bucket.*.bucket_lock.unlock(self.io);

            const old_value = probeForValue(key, bucket);

            if((old_value != null) != wants_present){
                return false;
            }

            const new_value = comp_function(key, old_value);

            if(equal(old_value, new_value)){
                return false;
            }

            return try performOperation(self, key, old_value, new_value, bucket);

        }



        fn performOperation(self:*Self, key:K, old_value:?V, new_value:?V, bucket:*Bucket) !bool {

            const state: OpState = .{
                .new_value_is_null =  new_value == null,
                .old_value_is_null = old_value == null
            };

            switch (state) {
                .{ .new_value_is_null = false, .old_value_is_null = true } => {
                    try insert(self, bucket, key, new_value.?);
                    return true;
                },
                .{ .new_value_is_null = true, .old_value_is_null = false } => return try unlink(self, bucket, key),
                .{ .new_value_is_null = false, .old_value_is_null = false } => return try replace(self, bucket, key, new_value.?),
                .{ .new_value_is_null = true, .old_value_is_null = true } => return false,
            }

        }


        pub fn deregister(self:*Self) !void {

            try self.epoch_handler.deregister();
            registered = false;

        }

        fn isPresent(key:K, bucket:*Bucket) bool {

            return probeForValue(key, bucket) != null;

        }

        fn getBucket(self:*Self, key:K) *Bucket {

            const hash_code = Context.hash(key);
            const bucket_slot = hash_code % self.nbr_of_buckets;

            return &self.buckets[bucket_slot];

        }



        fn probeForValue(key:K, bucket:*Bucket) ?V {

            var start_node = bucket.*.first_node.load(.acquire);

            while(start_node)|node|{

                const key_found = node.*.entry.key;

                if(Context.equals(key, key_found)){

                    return node.*.entry.value;

                }

                start_node = node.next_node.load(.acquire);

            }

            return null;

        }
        
        
      //only to be called when holding the relevant bucket mutex
        fn putNoCondition(self:*Self, bucket:*Bucket, key:K, value:V) !void {

            const existed_prior = try replace(self, bucket, key, value);

            if(!existed_prior){

                try insert(self, bucket, key, value);

            }

        }

        fn insert(self:*Self,bucket:*Bucket,  key:K, value:V) !void {

            const new_entry:Entry = .{ .key = key, .value = value };
            const new_node = try self.alloc.create(Node);
            new_node.* = .{ .entry = new_entry };

            const curr_head_node = bucket.*.first_node.load(.monotonic);
            new_node.*.next_node.store(curr_head_node, .release);
            bucket.*.first_node.store(new_node, .release);



        }

        fn replace(self:*Self, bucket:*Bucket, key:K, new_value:V) !bool {
            
            const search_result = performeSearch(bucket.*.first_node.load(.monotonic), key);
            
            if(search_result)|result| {

                const new_node = try self.alloc.create(Node);
                const entry:Entry = .{ .key = key, .value = new_value };
                
                new_node.* = .{ .entry = entry };
                new_node.*.next_node.store(result.next_node, .monotonic);

                if(result.prior_node)|p_node|{

                    p_node.*.next_node.store(new_node, .release);

                } else {

                    bucket.*.first_node.store(new_node, .release);
                }

                try self.epoch_handler.retire(result.current_node.?);
                return true;

            }

            return false;
            
        }

        fn unlink(self:*Self, bucket:*Bucket, key:K) !bool{

            const search_result = performeSearch(bucket.*.first_node.load(.monotonic), key);

            if(search_result)|result|{
               @branchHint(.likely);
                const prev_node = result.prior_node;
                
                if(prev_node)|p_node| {
                    
                    p_node.*.next_node.store(result.next_node, .release);
                    
                } else {

                    bucket.*.first_node.store(result.next_node, .release);

                }

                try self.epoch_handler.retire(result.current_node.?);
                return true;

            }
            //key was not found during travese so we can just return false since we cannot find it and thus not delete it
            return false;


        }

        //should only be called when we hold the mutex for the bucket
        fn performeSearch(first_node:?*Node, key:K) ?TraverseResult {

            var prev_node:?*Node = null;
            var curr_node = first_node;

            while(curr_node)|node| {

                const key_found = node.*.entry.key;

                if(Context.equals(key, key_found)){

                    return TraverseResult{ .prior_node = prev_node, .current_node = node, .next_node = node.next_node.load(.monotonic) };


                }

                prev_node = node;
                curr_node = node.*.next_node.load(.monotonic);

            }

            return null;


        }


        fn freeBucketList(self:*Self, bucket:*Bucket) void {

            var curr_node= bucket.*.first_node.load(.monotonic);

            while(curr_node)|node| {

                const next_node = node.*.next_node.load(.monotonic);

                self.alloc.destroy(node);

                curr_node = next_node;

            }


        }

       inline fn ensureIsRegisted(self:*Self) !void{

            if(!registered){
                @branchHint(.unlikely);
                try self.epoch_handler.register();
                registered = true;
            }

        }


    };



}