const std = @import("std");
const Atomic = std.atomic.Value;
const lock = @import("../primitives/ReentrantLock.zig").ReentrantLock;
const ebr = @import("EpochHandle.zig").EpochHandle;


pub fn ConcurrentSkipList(comptime K: type, comptime V: type, comptime Context: type, comptime max_level: usize) type {

    //TODO: add comptime checks here

    return struct {

        const Self = @This();

        const Entry = struct {
            value: V,
            key: K,
        };

        const Node = struct {

            entry: Entry = undefined,
            level: usize,
            node_lock: lock = .init,
            forward_nodes: [max_level]Atomic(?*Node) = [_]Atomic(?*Node){Atomic(?*Node).init(null)} ** max_level,
            deleted: Atomic(bool) = Atomic(bool).init(false),
            superseded: Atomic(bool) = Atomic(bool).init(false),

        };


        const NodePair = struct {

            pred: *Node,
            succ: ?*Node,

        };


        const Candidate = union(enum) {
            absent,
            retry,
            found: *Node,
        };


        const LockOutcome = enum {
            locked,
            deleted,
            superseded,
        };


        const Cursor = struct {

            list: *Self,
            current_node: ?*Node,
            lower_bound: ?K,
            upper_bound: ?K,
            finished: bool = false,

            fn init(list: *Self, lower_bound: ?K, upper_bound: ?K) Cursor {
                list.epoch_handle.enter();

                var start_node = list.head;

                if (lower_bound) |bound| {
                    start_node = list.getPredecessor(bound);
                }

                return .{
                    .list = list,
                    .current_node = start_node.forward_nodes[0].load(.acquire),
                    .lower_bound = lower_bound,
                    .upper_bound = upper_bound,
                };
            }

            fn nextEntry(cursor: *Cursor) ?Entry {
                if (cursor.finished) {
                    return null;
                }

                while (cursor.current_node) |node| {

                    if (cursor.upper_bound) |bound| {
                        if (Context.compare(node.entry.key, bound) > 0) {
                            break;
                        }
                    }

                    cursor.current_node = node.forward_nodes[0].load(.acquire);

                    if (cursor.lower_bound) |bound| {
                        if (Context.compare(node.entry.key, bound) < 0) {
                            continue;
                        }
                    }

                    if (node.deleted.load(.acquire)) {
                        continue;
                    }

                    return node.entry;
                }

                cursor.release();
                return null;
            }

            fn release(cursor: *Cursor) void {
                if (cursor.finished) {
                    return;
                }

                cursor.finished = true;
                cursor.list.epoch_handle.leave();
            }

        };


        const Iterator = struct {

            cursor: Cursor,

            pub fn init(list: *Self) Iterator {
                return .{ .cursor = Cursor.init(list, null, null) };
            }

            pub fn next(it: *Iterator) ?K {
                const entry = it.cursor.nextEntry() orelse return null;
                return entry.key;
            }

            pub fn deinit(it: *Iterator) void {
                it.cursor.release();
            }

        };


        const LowerBoundIterator = struct {

            cursor: Cursor,

            pub fn init(list: *Self, lower_bound: K) LowerBoundIterator {
                return .{ .cursor = Cursor.init(list, lower_bound, null) };
            }

            pub fn next(it: *LowerBoundIterator) ?Entry {
                return it.cursor.nextEntry();
            }

            pub fn deinit(it: *LowerBoundIterator) void {
                it.cursor.release();
            }

        };


        const UpperBoundIterator = struct {

            cursor: Cursor,

            pub fn init(list: *Self, upper_bound: K) UpperBoundIterator {
                return .{ .cursor = Cursor.init(list, null, upper_bound) };
            }

            pub fn next(it: *UpperBoundIterator) ?Entry {
                return it.cursor.nextEntry();
            }

            pub fn deinit(it: *UpperBoundIterator) void {
                it.cursor.release();
            }

        };


        const RangedIterator = struct {

            cursor: Cursor,

            pub fn init(list: *Self, lower_bound: K, upper_bound: K) RangedIterator {
                return .{ .cursor = Cursor.init(list, lower_bound, upper_bound) };
            }

            pub fn next(it: *RangedIterator) ?Entry {
                return it.cursor.nextEntry();
            }

            pub fn deinit(it: *RangedIterator) void {
                it.cursor.release();
            }

        };



        threadlocal var thread_prng: ?std.Random.DefaultPrng = null;
        threadlocal var registered: bool = false;

        alloc: std.mem.Allocator,
        io: std.Io,
        head: *Node,
        epoch_handle: ebr(*Node),
        thread_handle: std.Thread = undefined,
        running_ebr: Atomic(bool) = Atomic(bool).init(false),

        pub fn init(alloc: std.mem.Allocator, io: std.Io) !Self {
            const head = try alloc.create(Node);
            head.* = .{ .entry = undefined, .level = max_level };

            const epoch_handle = try ebr(*Node).init(alloc, io, 3000, 6);

            return .{ .head = head, .alloc = alloc, .io = io, .epoch_handle = epoch_handle };
        }

        pub fn deinit(self: *Self) void {
            var curr_node: ?*Node = self.head;

            while (curr_node) |node| {
                curr_node = node.forward_nodes[0].load(.acquire);
                self.alloc.destroy(node);
            }

            self.epoch_handle.deinit();
        }


        pub fn startEbr(self: *Self, interval_time_micro: i64) !void {
            self.running_ebr.store(true, .release);

            self.thread_handle = try std.Thread.spawn(
                .{},
                runEbr,
                .{ self, interval_time_micro },
            );
        }

        fn runEbr(self: *Self, interval_time_micro: i64) !void {
            while (self.running_ebr.load(.acquire)) {
                self.epoch_handle.tryAdvance();

                try self.io.sleep(
                    .fromMicroseconds(interval_time_micro),
                    .awake,
                );
            }
        }

        pub fn stopEbr(self: *Self) void {
            self.running_ebr.store(false, .release);
            self.thread_handle.join();
        }


        pub fn finished(self: *Self) !void {
            try self.epoch_handle.deregister();
            registered = false;
        }

        inline fn ensureIsRegisted(self: *Self) !void {
            if (!registered) {
                @branchHint(.unlikely);
                try self.epoch_handle.register();
                registered = true;
            }
        }


        pub fn get(self: *Self, key: K) ?V {
            ensureIsRegisted(self) catch return null;

            self.epoch_handle.enter();
            defer self.epoch_handle.leave();

            const pred = getPredecessor(self, key);
            var next_node = pred.forward_nodes[0].load(.acquire);

            while (next_node) |next| {
                const compare_result = Context.compare(next.entry.key, key);

                if (compare_result > 0) {
                    return null;
                }

                if (compare_result == 0) {
                    if (next.deleted.load(.acquire)) {
                        return null;
                    }

                    return next.entry.value;
                }

                next_node = next.forward_nodes[0].load(.acquire);
            }

            return null;
        }

        pub fn contains(self: *Self, key: K) bool {
            return self.get(key) != null;
        }


        pub fn put(self: *Self, key: K, value: V) !bool {
            try ensureIsRegisted(self);

            self.epoch_handle.enter();
            defer self.epoch_handle.leave();

            var pairs: [max_level]NodePair = undefined;
            const node_level = getRandomLevel(self);
            var new_node: ?*Node = null;
            var published = false;

            defer {
                if (!published) {
                    if (new_node) |node| {
                        self.alloc.destroy(node);
                    }
                }
            }

            while (true) {
                findPredAndSucc(self, key, &pairs);

                if (pairs[0].succ) |successor| {
                    if (Context.compare(successor.entry.key, key) == 0 and !successor.deleted.load(.acquire)) {
                        return false;
                    }
                }

                if (new_node == null) {
                    new_node = try createNode(self, key, value, node_level);
                }

                const node = new_node.?;

                try lockPredecessors(self, &pairs, node_level);

                if (verifyNodes(&pairs, node_level)) {
                    for (0..node_level) |lvl| {
                        node.forward_nodes[lvl].store(pairs[lvl].succ, .monotonic);
                    }

                    linkNode(node, &pairs, node_level);
                    published = true;
                }

                try unlockPredecessors(self, &pairs, node_level);

                if (published) {
                    return true;
                }
            }
        }


        pub fn remove(self: *Self, key: K) !bool {
            try ensureIsRegisted(self);

            self.epoch_handle.enter();
            defer self.epoch_handle.leave();

            var pairs: [max_level]NodePair = undefined;

            while (true) {
                const victim = switch (findCandidate(self, key, &pairs)) {
                    .absent => return false,
                    .retry => continue,
                    .found => |node| node,
                };

                const node_level = victim.level;

                switch (lockTarget(self, victim)) {
                    .locked => {},
                    .deleted => return false,
                    .superseded => continue,
                }

                lockPredecessorsNoInterrupt(self, &pairs, node_level);

                const valid = verifyVictim(&pairs, victim, node_level);

                if (valid) {
                    victim.deleted.store(true, .release);
                    unlinkNode(victim, &pairs, node_level);
                }

                unlockPredecessorsAssumeOwnership(self, &pairs, node_level);
                victim.node_lock.unlockAssumeOwnership(self.io);

                if (valid) {
                    try self.epoch_handle.retire(victim);
                    return true;
                }
            }
        }


        pub fn replace(self: *Self, key: K, new_value: V) !bool {
            try ensureIsRegisted(self);

            self.epoch_handle.enter();
            defer self.epoch_handle.leave();

            var pairs: [max_level]NodePair = undefined;
            var new_node: ?*Node = null;
            var replaced = false;

            defer {
                if (!replaced) {
                    if (new_node) |node| {
                        self.alloc.destroy(node);
                    }
                }
            }

            while (true) {
                const target = switch (findCandidate(self, key, &pairs)) {
                    .absent => return false,
                    .retry => continue,
                    .found => |node| node,
                };

                if (new_node == null) {
                    new_node = try createNode(self, key, new_value, target.level);
                }

                const node = new_node.?;
                node.level = target.level;

                switch (lockTarget(self, target)) {
                    .locked => {},
                    .deleted => return false,
                    .superseded => continue,
                }

                lockPredecessorsNoInterrupt(self, &pairs, target.level);

                const valid = verifyVictim(&pairs, target, target.level);

                if (valid) {
                    for (0..target.level) |lvl| {
                        node.forward_nodes[lvl].store(target.forward_nodes[lvl].load(.monotonic), .monotonic);
                    }

                    linkNode(node, &pairs, target.level);
                    target.superseded.store(true, .release);
                    replaced = true;
                }

                unlockPredecessorsAssumeOwnership(self, &pairs, target.level);
                target.node_lock.unlockAssumeOwnership(self.io);

                if (replaced) {
                    try self.epoch_handle.retire(target);
                    return true;
                }
            }
        }

        pub fn iterator(self: *Self) !Iterator {
            try ensureIsRegisted(self);
            return Iterator.init(self);
        }

        pub fn lowerBoundIterator(self: *Self, lower_bound: K) !LowerBoundIterator {
            try ensureIsRegisted(self);
            return LowerBoundIterator.init(self, lower_bound);
        }

        pub fn upperBoundIterator(self: *Self, upper_bound: K) !UpperBoundIterator {
            try ensureIsRegisted(self);
            return UpperBoundIterator.init(self, upper_bound);
        }

        pub fn rangedIterator(self: *Self, lower_bound: K, upper_bound: K) !RangedIterator {
            try ensureIsRegisted(self);
            return RangedIterator.init(self, lower_bound, upper_bound);
        }


        fn getPredecessor(self: *Self, key: K) *Node {
            var predecessor = self.head;
            var level = max_level;

            while (level > 0) {
                level -= 1;

                while (predecessor.forward_nodes[level].load(.acquire)) |next| {
                    if (Context.compare(next.entry.key, key) >= 0) {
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



        fn findCandidate(self: *Self, key: K, pairs: *[max_level]NodePair) Candidate {
            findPredAndSucc(self, key, pairs);

            const target = pairs[0].succ orelse return .absent;

            if (Context.compare(target.entry.key, key) != 0) {
                return .absent;
            }

            if (target.deleted.load(.acquire)) {
                return .absent;
            }

            if (target.superseded.load(.acquire)) {
                return .retry;
            }

            return .{ .found = target };
        }


        fn lockTarget(self: *Self, target: *Node) LockOutcome {
            target.node_lock.lockNoInterrupt(self.io);

            if (target.deleted.load(.acquire)) {
                target.node_lock.unlockAssumeOwnership(self.io);
                return .deleted;
            }

            if (target.superseded.load(.acquire)) {
                target.node_lock.unlockAssumeOwnership(self.io);
                return .superseded;
            }

            return .locked;
        }

        fn lockPredecessors(self: *Self, pairs: *[max_level]NodePair, level: usize) !void {
            for (0..level) |i| {
                try pairs[i].pred.node_lock.lock(self.io);
            }
        }

        fn unlockPredecessors(self: *Self, pairs: *[max_level]NodePair, level: usize) !void {
            for (0..level) |i| {
                try pairs[i].pred.node_lock.unlock(self.io);
            }
        }

        fn lockPredecessorsNoInterrupt(self: *Self, pairs: *[max_level]NodePair, level: usize) void {
            for (0..level) |i| {
                pairs[i].pred.node_lock.lockNoInterrupt(self.io);
            }
        }

        fn unlockPredecessorsAssumeOwnership(self: *Self, pairs: *[max_level]NodePair, level: usize) void {
            for (0..level) |i| {
                pairs[i].pred.node_lock.unlockAssumeOwnership(self.io);
            }
        }


        fn linkNode(node: *Node, pairs: *[max_level]NodePair, level: usize) void {
            for (0..level) |lvl| {
                pairs[lvl].pred.forward_nodes[lvl].store(node, .release);
            }
        }


        fn unlinkNode(victim: *Node, pairs: *[max_level]NodePair, level: usize) void {
            for (0..level) |lvl| {
                const successor = victim.forward_nodes[lvl].load(.acquire);
                pairs[lvl].pred.forward_nodes[lvl].store(successor, .release);
            }
        }

        fn stale(n: *Node) bool {
            return n.deleted.load(.acquire) or n.superseded.load(.acquire);
        }


        fn verifyVictim(pairs: *[max_level]NodePair, victim: *Node, node_level: usize) bool {
            for (0..node_level) |lvl| {
                const pred = pairs[lvl].pred;

                if (stale(pred) or pred.forward_nodes[lvl].load(.acquire) != victim) {
                    return false;
                }
            }

            return true;
        }


        fn verifyNodes(pairs: *[max_level]NodePair, node_level: usize) bool {
            for (0..node_level) |i| {
                const pred = pairs[i].pred;

                if (pred.forward_nodes[i].load(.acquire) != pairs[i].succ) {
                    return false;
                }

                if (stale(pred)) {
                    return false;
                }

                if (pairs[i].succ) |succ| {
                    if (stale(succ)) {
                        return false;
                    }
                }
            }

            return true;
        }


        fn createNode(self: *Self, key: K, value: V, level: usize) !*Node {
            const node = try self.alloc.create(Node);
            node.* = .{ .level = level, .entry = .{ .key = key, .value = value } };
            return node;
        }

        fn getRandomLevel(self: *Self) usize {
            if (thread_prng == null) {
                @branchHint(.unlikely);

                var seed: u64 = undefined;
                self.io.random(std.mem.asBytes(&seed));
                thread_prng = std.Random.DefaultPrng.init(seed);
            }

            const random = thread_prng.?.random();
            var level: usize = 1;

            while (level < max_level and random.boolean()) {
                level += 1;
            }

            return level;
        }

    };

}