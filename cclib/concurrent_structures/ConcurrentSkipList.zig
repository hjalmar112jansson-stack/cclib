const std = @import("std");
const Atomic = std.atomic.Value;
const rand = std.Random;
const lock = @import("../primitives/ReentrantLock.zig").ReentrantLock;
const ebr = @import("EpochHandle.zig").EpochHandle;


//in desperate need of a rewrite!!

pub fn ConcurrentSkipList(comptime K:type, comptime V:type, comptime Context:type, comptime max_level:usize) type {

    return struct {

        const Self = @This();

        const Entry = struct {
          value: V,
          key:K,
        };

        const Node = struct {

            entry:Entry = undefined,
            level:usize,
            node_lock:lock = .init,
            forward_nodes: [max_level]Atomic(?*Node) = [_]Atomic(?*Node){Atomic(?*Node).init(null)} ** max_level,
            deleted:Atomic(bool) = Atomic(bool).init(false),
            superseded:Atomic(bool) = Atomic(bool).init(false),

        };

        const NodePair = struct {

            pred:*Node,
            succ:?*Node,

        };

        const Iterator = struct {

            list:*Self,
            current_node:?*Node,
            finished:bool = false,

            pub fn init(self:*Self) Iterator {

                self.epoch_handle.enter();
                return Iterator{ .list = self, .current_node = self.head.*.forward_nodes[0].load(.acquire) };

            }

            pub fn next(it:*Iterator) ?K {

                if(it.finished){
                    return null;
                }

                while(it.current_node)|node|{

                    it.current_node = node.forward_nodes[0].load(.acquire);

                    if(node.*.deleted.load(.acquire)){
                        continue;
                    }

                    return node.*.entry.key;


                }

                it.release();
                return null;

            }

            pub fn deinit(it: *Iterator) void {
                it.release();
            }

            fn release(it: *Iterator) void {
                if (it.finished) return;
                it.finished = true;
                it.list.epoch_handle.leave();
            }



        };

        const LowerBoundIterator = struct {
          list:*Self,
          current_node: ?*Node,
          lower_bound:K,
          finished:bool = false,

          pub fn init(list: *Self, lower_bound: K) LowerBoundIterator {
              list.epoch_handle.enter();

              const pred = list.getPredecessor(lower_bound);
              return .{
                  .list = list,
                  .current_node = pred.forward_nodes[0].load(.acquire),
                  .lower_bound = lower_bound,
              };
          }

          pub fn next(it: *LowerBoundIterator) ?Entry {
              if (it.finished){
                  return null;
              }

              while (it.current_node) |node| {

                  it.current_node = node.forward_nodes[0].load(.acquire);

                  if (Context.compare(node.entry.key, it.lower_bound) < 0) {
                      continue;
                  }


                  if (node.deleted.load(.acquire)){
                      continue;
                  }

                  return node.entry;
              }

              it.release();
              return null;
          }

          pub fn deinit(it: *LowerBoundIterator) void {
              it.release();
          }

          fn release(it: *LowerBoundIterator) void {
              if (it.finished) return;
              it.finished = true;
              it.list.epoch_handle.leave();
          }
        };

        const UpperBoundIterator = struct {
            list: *Self,
            current_node: ?*Node,
            upper_bound: K,
            finished: bool = false,

            pub fn init(list: *Self, upper_bound: K) UpperBoundIterator {
                list.epoch_handle.enter();

                return .{
                    .list = list,
                    .current_node = list.head.forward_nodes[0].load(.acquire),
                    .upper_bound = upper_bound,
                };
            }

            pub fn next(it: *UpperBoundIterator) ?Entry {
                if (it.finished) {
                    return null;
                }

                while (it.current_node) |node| {

                    if (Context.compare(node.entry.key, it.upper_bound) > 0){
                        break;
                    }

                    it.current_node = node.forward_nodes[0].load(.acquire);

                    if (node.deleted.load(.acquire)) {
                        continue;
                    }

                    return node.entry;
                }

                it.release();
                return null;
            }

            pub fn deinit(it: *UpperBoundIterator) void {
                it.release();
            }

            fn release(it: *UpperBoundIterator) void {
                if (it.finished) return;
                it.finished = true;
                it.list.epoch_handle.leave();
            }

        };

        const RangedIterator = struct {

            list: *Self,
            current_node: ?*Node,
            lower_bound: K,
            upper_bound: K,
            finished: bool = false,

            pub fn init(list: *Self, lower_bound: K, upper_bound: K) RangedIterator {
                list.epoch_handle.enter();
                const pred = list.getPredecessor(lower_bound);

                return .{
                    .list = list,
                    .current_node = pred.forward_nodes[0].load(.acquire),
                    .lower_bound = lower_bound,
                    .upper_bound = upper_bound,
                };
            }

            pub fn next(it: *RangedIterator) ?Entry {
                if (it.finished) {
                    return null;
                }

                while (it.current_node) |node| {

                    if (Context.compare(node.entry.key, it.upper_bound) > 0) {
                        break;
                    }

                    it.current_node = node.forward_nodes[0].load(.acquire);

                    if (Context.compare(node.entry.key, it.lower_bound) < 0) {
                        continue;
                    }

                    if (node.deleted.load(.acquire)) {
                        continue;
                    }

                    return node.entry;
                }

                it.release();
                return null;
            }

            pub fn deinit(it: *RangedIterator) void {
                it.release();
            }

            fn release(it: *RangedIterator) void {
                if (it.finished) return;
                it.finished = true;
                it.list.epoch_handle.leave();
            }


        };

         threadlocal var thread_prng: ?std.Random.DefaultPrng = null;
         threadlocal var registered:bool = false;

        alloc:std.mem.Allocator,
        io:std.Io,
        head:*Node,
        epoch_handle:ebr(*Node),
        thread_handle:std.Thread = undefined,
        running_ebr:Atomic(bool) = Atomic(bool).init(false),

        pub fn init(alloc: std.mem.Allocator, io: std.Io) !Self {
            const head = try alloc.create(Node);
            head.* = .{ .entry = undefined, .level = max_level };

            const epoch_handle = try ebr(*Node).init(alloc, io, 3000, 6);

            return .{ .head = head, .alloc = alloc, .io = io, .epoch_handle = epoch_handle };
        }

        pub fn deinit(self:*Self) void {

            var curr_node:?*Node = self.*.head;

            while(curr_node)|node| {

                curr_node = node.*.forward_nodes[0].load(.acquire);

                self.alloc.destroy(node);

            }

            self.epoch_handle.deinit();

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

                self.epoch_handle.tryAdvance();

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

        pub fn finished(self:*Self) !void {

            try self.epoch_handle.deregister();
            registered = false;

        }


        pub fn get(self:*Self, key:K) ?V {

            ensureIsRegisted(self) catch return null;

            self.epoch_handle.enter();
            defer self.epoch_handle.leave();

            const pred = getPredecessor(self, key);

            var next_node = pred.*.forward_nodes[0].load(.acquire);

            while(next_node)|next|{

                const compare_result = Context.compare(next.*.entry.key, key);
                const deleted = next.*.deleted.load(.acquire);

                if(compare_result == 0 and !deleted){
                    return next.*.entry.value;
                }

                if((compare_result == 0 and deleted) or compare_result > 0){
                    return null;
                }

                next_node = next.*.forward_nodes[0].load(.acquire);

            }

            return null;

        }

        pub fn contains(self:*Self, key:K) bool {

            return self.get(key) != null;

        }


        pub fn put(self: *Self, key: K, value: V) !bool {
            try ensureIsRegisted(self);

            self.epoch_handle.enter();
            defer self.epoch_handle.leave();

            var pairs: [max_level]NodePair = undefined;
            const node_level = getRandomLevel(self);
            var published = false;
            var new_node:?*Node = null;

            defer{

                if(!published){
                    if(new_node)|node| {
                        self.alloc.destroy(node);
                    }
                }

            }

            while(true){

                findPredAndSucc(self, key, &pairs);

                if(pairs[0].succ)|successor|{

                    if(Context.compare(successor.*.entry.key, key) == 0 and !successor.*.deleted.load(.acquire)){
                        return false;
                    }

                }

                if(new_node == null){
                    new_node = try self.alloc.create(Node);
                    new_node.?.* = .{ .level = node_level, .entry = .{.key = key, .value = value } };
                }

                const node = new_node.?;

                for(0..node_level)|i| {

                   try pairs[i].pred.*.node_lock.lock(self.io);

                }

                if(verifyNodes(&pairs, node_level)){

                    for (0..node_level) |lvl| {
                        node.*.forward_nodes[lvl].store(pairs[lvl].succ, .monotonic);
                    }

                    for (0..node_level) |lvl| {
                        pairs[lvl].pred.forward_nodes[lvl].store(node, .release);
                    }

                    published = true;
                }

                for(0..node_level)|i| {

                   try pairs[i].pred.*.node_lock.unlock(self.io);

                }

                if(published){
                    return true;
                }

            }

        }


        pub fn remove(self:*Self, key:K) !bool {

            try ensureIsRegisted(self);

            self.epoch_handle.enter();
            defer self.epoch_handle.leave();

            var pairs:[max_level]NodePair = undefined;


            while(true){

                findPredAndSucc(self, key, &pairs);

                const victim = pairs[0].succ orelse return false;


                if(Context.compare(victim.*.entry.key, key) != 0){
                    return false;
                }

                if(victim.*.deleted.load(.acquire)){
                    return false;
                }

                if (victim.*.superseded.load(.acquire)) {
                    continue;
                }

                const node_level = victim.*.level;

                 victim.*.node_lock.lockNoInterrupt(self.io);

                if(victim.*.deleted.load(.monotonic)){
                     victim.*.node_lock.unlockAssumeOwnership(self.io);
                    return false;
                }

                if (victim.*.superseded.load(.monotonic)){
                     victim.*.node_lock.unlockAssumeOwnership(self.io);
                    continue;
                }

                for(0..node_level)|i| {
                     pairs[i].pred.*.node_lock.lockNoInterrupt(self.io);
                }

                const valid = verifyVictim(&pairs, victim, node_level);

                if(valid){
                    victim.*.deleted.store(true, .release);
                    for(0..node_level)|lvl| {
                        const successor = victim.*.forward_nodes[lvl].load(.acquire);
                        pairs[lvl].pred.*.forward_nodes[lvl].store(successor, .release);
                    }
                }

                for(0..node_level)|i| {
                     pairs[i].pred.*.node_lock.unlockAssumeOwnership(self.io);
                }
                try victim.*.node_lock.unlock(self.io);

                if(valid){
                    try self.epoch_handle.retire(victim);
                    return true;
                }

            }

        }

        pub fn replace(self:*Self, key:K, new_value:V) !bool {

            try ensureIsRegisted(self);
            self.epoch_handle.enter();
            defer self.epoch_handle.leave();

            var new_node:?*Node = null;
            var replaced = false;
            var pairs:[max_level]NodePair = undefined;

            defer{
                if(!replaced){
                    if(new_node)|node| {
                        self.alloc.destroy(node);
                    }
                }
            }

            while(true){

                findPredAndSucc(self, key, &pairs);

                const target = pairs[0].succ orelse return false;

                if(Context.compare(target.*.entry.key, key) != 0){
                    return false;
                }

                if(target.*.deleted.load(.acquire)){
                    return false;
                }

                if(target.*.superseded.load(.acquire)){
                    continue;
                }

                if(new_node == null){
                    new_node = try self.alloc.create(Node);
                    new_node.?.* = .{ .level = target.*.level, .entry = .{.key = key, .value = new_value} };
                }

                const node = new_node.?;

                node.level = target.*.level;

                target.*.node_lock.lockNoInterrupt(self.io);

                if(target.*.deleted.load(.monotonic)){
                    target.*.node_lock.unlockAssumeOwnership(self.io);
                    return false;
                }

                if(target.*.superseded.load(.acquire)){
                    target.*.node_lock.unlockAssumeOwnership(self.io);
                    continue;
                }

                for(0..target.*.level)|i| {

                    pairs[i].pred.node_lock.lockNoInterrupt(self.io);

                }

                const valid = verifyVictim(&pairs, target, target.*.level);

                if(valid){

                    for(0..target.*.level)|i| {
                        node.*.forward_nodes[i].store(target.*.forward_nodes[i].load(.monotonic), .monotonic);
                    }
                    for(0..target.*.level)|i| {
                        pairs[i].pred.forward_nodes[i].store(node, .release);
                    }
                    target.*.superseded.store(true, .release);
                    replaced = true;
                }

                for(0..target.*.level)|i| {
                    pairs[i].pred.node_lock.unlockAssumeOwnership(self.io);
                }

                target.*.node_lock.unlockAssumeOwnership(self.io);

                if(replaced){
                    try self.epoch_handle.retire(target);
                    return true;
                }

            }

        }

        pub fn iterator(self:*Self) !Iterator {

            try ensureIsRegisted(self);
            return Iterator.init(self);

        }

        pub fn lowerBoundIterator(self:*Self, lower_bound:K) !LowerBoundIterator {

            try ensureIsRegisted(self);
            return LowerBoundIterator.init(self, lower_bound);

        }

        pub fn upperBoundIterator(self:*Self, upper_bound:K) !UpperBoundIterator{

            try ensureIsRegisted(self);
            return UpperBoundIterator.init(self, upper_bound);

        }

        pub fn rangedIterator(self:*Self, lower_bound:K, upper_bound:K) !RangedIterator {

            try ensureIsRegisted(self);
            return RangedIterator.init(self, lower_bound, upper_bound);

        }


        fn stale(n: *Node) bool {
            return n.deleted.load(.acquire) or n.superseded.load(.acquire);
        }

        fn verifyVictim(pairs: *[max_level]NodePair, victim: *Node, node_level: usize) bool {
            for (0..node_level) |lvl| {
                const pred = pairs[lvl].pred;
                if (stale(pred) or pred.forward_nodes[lvl].load(.acquire) != victim){
                    return false;
                }
            }
            return true;
        }

        fn verifyNodes(pairs: *[max_level]NodePair, node_level: usize) bool {
            for (0..node_level) |i| {
                const pred = pairs[i].pred;
                if (pred.forward_nodes[i].load(.acquire) != pairs[i].succ){
                    return false;
                }
                if (stale(pred)) {
                    return false;
                }
                if (pairs[i].succ) |s| {
                    if (stale(s)){
                        return false;
                    }
                }
            }
            return true;
        }

        fn getPredecessor(self:*Self, key:K) *Node {

            var predecessor = self.head;
            var level = max_level;

            while(level > 0){
                level -= 1;

                while(predecessor.*.forward_nodes[level].load(.acquire))|next| {

                    if(Context.compare(next.*.entry.key, key) >= 0){
                        break;
                    }

                    predecessor = next;

                }

            }

            return predecessor;

        }

        fn findPredAndSucc(self: *Self, key: K, pairs: *[max_level]NodePair) void {
            var current = self.head;
            var level = max_level;

            while (level > 0) {
                level -= 1;

                var succ = current.forward_nodes[level].load(.acquire);
                while (succ) |next| {
                    if (Context.compare(next.entry.key, key) >= 0) {
                     break;
                    }
                    current = next;
                    succ = current.forward_nodes[level].load(.acquire);
                }

                pairs[level] = .{ .pred = current, .succ = succ };
            }
        }

        fn getRandomLevel(self: *Self) usize {
            if (thread_prng == null) {
                @branchHint(.unlikely);
                var seed: u64 = undefined;
                self.io.random(std.mem.asBytes(&seed));
                thread_prng = std.Random.DefaultPrng.init(seed);
            }

            if (thread_prng) |*prng| {
                const random = prng.random();

                var level: usize = 1;

                while (level < max_level and random.boolean()) {
                    level += 1;
                }

                return level;
            }

            unreachable;
        }

        pub inline fn ensureIsRegisted(self:*Self) !void{

            if(!registered){
                @branchHint(.unlikely);
                try self.epoch_handle.register();
                registered = true;
            }

        }

    };

}