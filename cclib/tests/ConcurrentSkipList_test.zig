const std = @import("std");
const ConcurrentSkipList = @import("../concurrent_structures/ConcurrentSkipListMap.zig").ConcurrentSkipList;

const U64Context = struct {
    pub fn compare(a: u64, b: u64) i8 {
        return if (a < b) -1 else if (a > b) 1 else 0;
    }
};

const SkipList = ConcurrentSkipList(u64, u64, U64Context, 16);

test "empty skiplist operations" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var list = try ConcurrentSkipList(u64, u64, U64Context, 16).init(alloc, threaded.io());
    defer list.deinit();

    try std.testing.expectEqual(@as(?u64, null), list.get(10));
    try std.testing.expect(!(try list.remove(10)));

    var it = try list.iterator();
    try std.testing.expectEqual(@as(?u64, null), it.next());

    try list.finished();
}

test "put and get basic values with boundary keys" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var list = try SkipList.init(alloc, threaded.io());
    defer list.deinit();

    const min_key: u64 = 0;
    const max_key: u64 = std.math.maxInt(u64);

    try std.testing.expect(try list.put(min_key, 100));
    try std.testing.expect(try list.put(max_key, 200));

    try std.testing.expectEqual(@as(?u64, 100), list.get(min_key));
    try std.testing.expectEqual(@as(?u64, 200), list.get(max_key));

    try std.testing.expect(try list.remove(min_key));
    try std.testing.expectEqual(@as(?u64, null), list.get(min_key));

    try list.finished();
}

test "put rejects duplicate keys without overwriting" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var list = try SkipList.init(alloc, threaded.io());
    defer list.deinit();

    try std.testing.expect(try list.put(10, 100));
    try std.testing.expect(!(try list.put(10, 999)));

    try std.testing.expectEqual(@as(?u64, 100), list.get(10));

    try list.finished();
}

test "remove existing, missing, head, and tail keys" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var list = try SkipList.init(alloc, threaded.io());
    defer list.deinit();

    try std.testing.expect(try list.put(10, 100));
    try std.testing.expect(try list.put(20, 200));
    try std.testing.expect(try list.put(30, 300));

    // Remove middle
    try std.testing.expect(try list.remove(20));
    try std.testing.expectEqual(@as(?u64, null), list.get(20));

    // Remove head and tail
    try std.testing.expect(try list.remove(10));
    try std.testing.expect(try list.remove(30));

    try std.testing.expectEqual(@as(?u64, null), list.get(10));
    try std.testing.expectEqual(@as(?u64, null), list.get(30));

    // Non-existent key removals
    try std.testing.expect(!(try list.remove(20)));
    try std.testing.expect(!(try list.remove(40)));

    try list.finished();
}

test "removed keys can be reinserted" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var list = try SkipList.init(alloc, threaded.io());
    defer list.deinit();

    try std.testing.expect(try list.put(10, 100));
    try std.testing.expect(try list.remove(10));

    try std.testing.expect(try list.put(10, 999));
    try std.testing.expectEqual(@as(?u64, 999), list.get(10));

    try list.finished();
}

test "iterator returns keys in sorted order" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var list = try SkipList.init(alloc, threaded.io());
    defer list.deinit();

    const insertion_order = [_]u64{ 50, 10, 40, 20, 30 };

    for (insertion_order) |key| {
        try std.testing.expect(try list.put(key, key * 10));
    }

    const expected = [_]u64{ 10, 20, 30, 40, 50 };

    var it = try list.iterator();
    var index: usize = 0;

    while (it.next()) |key| {
        try std.testing.expect(index < expected.len);
        try std.testing.expectEqual(expected[index], key);
        index += 1;
    }

    try std.testing.expectEqual(expected.len, index);

    try list.finished();
}

test "bulk interleaved insert, remove, and verify skiplist" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var list = try SkipList.init(alloc, threaded.io());
    defer list.deinit();

    const count: u64 = 1000;

    // Pseudo-random / non-sequential insertions
    var i: u64 = 0;
    while (i < count) : (i += 1) {
        const key = (i * 37) % count; // Scramble insertion pattern
        _ = try list.put(key, key * 10);
    }

    // Verify all keys present
    i = 0;
    while (i < count) : (i += 1) {
        try std.testing.expectEqual(@as(?u64, i * 10), list.get(i));
    }

    // Remove even keys
    i = 0;
    while (i < count) : (i += 2) {
        try std.testing.expect(try list.remove(i));
        try std.testing.expectEqual(@as(?u64, null), list.get(i));
    }

    // Verify iterator yields only odd keys in ascending order
    var it = try list.iterator();
    var expected: u64 = 1;

    while (it.next()) |actual| {
        try std.testing.expectEqual(expected, actual);
        expected += 2;
    }

    try std.testing.expectEqual(count + 1, expected);

    try list.finished();
}

test "multiple independent iterators" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var list = try SkipList.init(alloc, threaded.io());
    defer list.deinit();

    const keys = [_]u64{ 5, 15, 25, 35, 45 };
    for (keys) |k| {
        try std.testing.expect(try list.put(k, k * 2));
    }

    // Create two independent iterators over the same list state
    var it1 = try list.iterator();
    var it2 = try list.iterator();

    // Advance it1 partially
    try std.testing.expectEqual(@as(?u64, 5), it1.next());
    try std.testing.expectEqual(@as(?u64, 15), it1.next());

    // Advance it2 from the beginning independently
    try std.testing.expectEqual(@as(?u64, 5), it2.next());

    // Continue it1
    try std.testing.expectEqual(@as(?u64, 25), it1.next());

    // Continue it2
    try std.testing.expectEqual(@as(?u64, 15), it2.next());
    try std.testing.expectEqual(@as(?u64, 25), it2.next());

    try list.finished();
}

test "stress test large scale elements (10,000 items)" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var list = try SkipList.init(alloc, threaded.io());
    defer list.deinit();

    const count: u64 = 10_000;

    // Insert 10,000 items in reverse order to stress height/pointer linkages
    var i: u64 = count;
    while (i > 0) {
        i -= 1;
        try std.testing.expect(try list.put(i, i + 100));
    }

    // Verify all keys via get
    i = 0;
    while (i < count) : (i += 1) {
        try std.testing.expectEqual(@as(?u64, i + 100), list.get(i));
    }

    // Verify iterator traverses all elements in strict ascending order
    var it = try list.iterator();
    var expected_key: u64 = 0;
    var total_visited: usize = 0;

    while (it.next()) |key| {
        try std.testing.expectEqual(expected_key, key);
        expected_key += 1;
        total_visited += 1;
    }

    try std.testing.expectEqual(count, total_visited);

    try list.finished();
}

test "randomized insertions and deletions with PRNG" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var list = try SkipList.init(alloc, threaded.io());
    defer list.deinit();

    var prng = std.Random.DefaultPrng.init(1337);
    const random = prng.random();

    const total_ops: usize = 500;
    var keys_inserted = std.AutoHashMap(u64, void).init(alloc);
    defer keys_inserted.deinit();

    // Perform random puts
    var op: usize = 0;
    while (op < total_ops) : (op += 1) {
        const key = random.intRangeAtMost(u64, 0, 2000);
        const val = key * 5;
        const inserted = try list.put(key, val);
        if (inserted) {
            try keys_inserted.put(key, {});
            try std.testing.expectEqual(@as(?u64, val), list.get(key));
        } else {
            // Duplicate keys should be rejected
            try std.testing.expectEqual(@as(?u64, val), list.get(key)); // or verify existing value
        }
    }

    // Verify all keys currently in hashmap are present in the skiplist
    var it_keys = keys_inserted.keyIterator();
    while (it_keys.next()) |k| {
        try std.testing.expect(list.get(k.*) != null);
    }

    // Remove a random subset of inserted keys
    var remove_it = keys_inserted.keyIterator();
    while (remove_it.next()) |k| {
        if (random.boolean()) {
            const removed = try list.remove(k.*);
            try std.testing.expect(removed);
            try std.testing.expectEqual(@as(?u64, null), list.get(k.*));
            _ = keys_inserted.remove(k.*);
        }
    }

    try list.finished();
}




//concurrent testing here ------


test "general concurrent run" {

    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();


    var concurrentList = try SkipList.init(alloc, threaded.io());
    defer concurrentList.deinit();

    try concurrentList.startEbr(350);
    defer concurrentList.stopEbr();

    var threads:[8]std.Thread = undefined;

    for(&threads)|*thread| {


        thread.* = try std.Thread.spawn( .{}, workWrapper, .{&concurrentList});

    }


    for (&threads) |*thread| {
        thread.*.join();
    }

    var valid = true;

    var iterator = try concurrentList.iterator();
    var prior:u64 = 0;
    while(iterator.next())|next| {

        if(prior > next){
            valid = false;
        }

        prior = next;
    }

    try concurrentList.finished();

    try std.testing.expectEqual(true, valid);

}


fn workWrapper(test_map:*SkipList) void {

    doWork(test_map) catch std.debug.print("Worker failed: {}\n", .{ std.Thread.getCurrentId()});

}

fn doWork(test_map:*SkipList) !void {


    var counter:u32 = 0;

    var prng = std.Random.DefaultPrng.init(12345);
    const rand = prng.random();

    while(counter < 200000){

        const operation = rand.intRangeAtMost(u64, 0, 3);
        const key = rand.intRangeAtMost(u64, 0 ,35000);

        switch (operation) {
            0 => _ =  try test_map.put(key, key),
            1 => _ =  test_map.get(key),
           2 => _ =  try test_map.remove(key),
            3 => _ =  try test_map.replace(key, 100000),
            else => continue,

        }

        counter+=1;


    }

    test_map.*.finished() catch return;

}


test "elements stay order in a concurrent enviroment" {

    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var list= try SkipList.init(alloc, threaded.io());
    defer list.deinit();

    try list.startEbr(350);
    defer list.stopEbr();

    var threads:[8]std.Thread = undefined;

    for(&threads)|*thread| {


        thread.* = try std.Thread.spawn( .{}, workWrapper, .{&list});

    }

    for (&threads) |*thread| {
        thread.*.join();
    }

    var iterator = try list.iterator();

    var correct:bool = true;
    var prior:u64 = 0;

    while(iterator.next())|value| {

        if(value < prior){
            correct = false;
        }

        prior = value;

    }

    try list.finished();

    try std.testing.expectEqual(true, correct);


}

const Atomic = std.atomic.Value;

// ---------- helpers ----------

/// Walks the list, asserts strictly ascending keys, returns element count.
fn countAndCheckSorted(list: *SkipList) !usize {
    var it = try list.iterator();
    var count: usize = 0;
    var prior: ?u64 = null;
    while (it.next()) |k| {
        if (prior) |p| try std.testing.expect(k > p);
        prior = k;
        count += 1;
    }
    return count;
}

fn bumpFailure(failures: *Atomic(u32)) void {
    _ = failures.fetchAdd(1, .monotonic);
}

// ---------- 1 + 2: disjoint keys (contiguous ranges / interleaved keys) ----------

const DisjointCtx = struct {
    list: *SkipList,
    start: u64,
    stride: u64,
    count: u64,
    failures: *Atomic(u32),
};

fn disjointWorker(ctx: DisjointCtx) void {
    disjointBody(ctx) catch bumpFailure(ctx.failures);
}

fn disjointBody(ctx: DisjointCtx) !void {
    defer ctx.list.finished() catch bumpFailure(ctx.failures);

    var j: u64 = 0;
    while (j < ctx.count) : (j += 1) {
        const key = ctx.start + j * ctx.stride;
        if (!(try ctx.list.put(key, key * 3))) return error.UnexpectedDuplicate;
    }

    j = 0;
    while (j < ctx.count) : (j += 1) {
        const key = ctx.start + j * ctx.stride;
        if (ctx.list.get(key) != key * 3) return error.MissingOwnKey;
    }

    // remove odd-indexed keys; we own them, so every remove must succeed
    j = 1;
    while (j < ctx.count) : (j += 2) {
        const key = ctx.start + j * ctx.stride;
        if (!(try ctx.list.remove(key))) return error.RemoveOwnKeyFailed;
        if (ctx.list.get(key) != null) return error.KeyStillVisible;
    }
}

fn runDisjoint(interleaved: bool) !void {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var list = try SkipList.init(alloc, threaded.io());
    defer list.deinit();

    try list.startEbr(350);
    defer list.stopEbr();

    const n_threads = 8;
    const per_thread: u64 = 2000;

    var failures = Atomic(u32).init(0);
    var threads: [n_threads]std.Thread = undefined;

    for (&threads, 0..) |*t, idx| {
        const i: u64 = idx;
        t.* = try std.Thread.spawn(.{}, disjointWorker, .{DisjointCtx{
            .list = &list,
            .start = if (interleaved) i else i * per_thread,
            .stride = if (interleaved) @as(u64, n_threads) else 1,
            .count = per_thread,
            .failures = &failures,
        }});
    }
    for (&threads) |*t| t.join();

    try std.testing.expectEqual(@as(u32, 0), failures.load(.monotonic));

    for (0..n_threads) |idx| {
        const i: u64 = idx;
        const start = if (interleaved) i else i * per_thread;
        const stride: u64 = if (interleaved) n_threads else 1;
        var j: u64 = 0;
        while (j < per_thread) : (j += 1) {
            const key = start + j * stride;
            const expected: ?u64 = if (j % 2 == 0) key * 3 else null;
            try std.testing.expectEqual(expected, list.get(key));
        }
    }

    try std.testing.expectEqual(@as(usize, n_threads * per_thread / 2), try countAndCheckSorted(&list));
    try list.finished();
}

test "concurrent: disjoint contiguous key ranges per thread" {
    try runDisjoint(false);
}

// Threads never touch the same key, but their nodes are neighbours, so they
// constantly contend on the same predecessors' locks.
test "concurrent: interleaved keys share predecessors" {
    try runDisjoint(true);
}

// ---------- 3: contended put, exactly one winner per key ----------

const RaceCtx = struct {
    list: *SkipList,
    thread_index: u64,
    n_keys: u64,
    wins: *Atomic(u64),
    failures: *Atomic(u32),
};

fn racePutWorker(ctx: RaceCtx) void {
    racePutBody(ctx) catch bumpFailure(ctx.failures);
}

fn racePutBody(ctx: RaceCtx) !void {
    defer ctx.list.finished() catch bumpFailure(ctx.failures);

    var local_wins: u64 = 0;
    // each thread starts at a different offset so they collide in varying orders
    var j: u64 = 0;
    while (j < ctx.n_keys) : (j += 1) {
        const key = (j + ctx.thread_index * 251) % ctx.n_keys;
        if (try ctx.list.put(key, key)) local_wins += 1;
    }
    _ = ctx.wins.fetchAdd(local_wins, .monotonic);
}

test "concurrent: every key is inserted by exactly one thread" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var list = try SkipList.init(alloc, threaded.io());
    defer list.deinit();

    try list.startEbr(350);
    defer list.stopEbr();

    const n_threads = 8;
    const n_keys: u64 = 5000;

    var wins = Atomic(u64).init(0);
    var failures = Atomic(u32).init(0);
    var threads: [n_threads]std.Thread = undefined;

    for (&threads, 0..) |*t, idx| {
        t.* = try std.Thread.spawn(.{}, racePutWorker, .{RaceCtx{
            .list = &list,
            .thread_index = idx,
            .n_keys = n_keys,
            .wins = &wins,
            .failures = &failures,
        }});
    }
    for (&threads) |*t| t.join();

    try std.testing.expectEqual(@as(u32, 0), failures.load(.monotonic));
    try std.testing.expectEqual(n_keys, wins.load(.monotonic));
    try std.testing.expectEqual(@as(usize, n_keys), try countAndCheckSorted(&list));

    var k: u64 = 0;
    while (k < n_keys) : (k += 1) {
        try std.testing.expectEqual(@as(?u64, k), list.get(k));
    }

    try list.finished();
}

// ---------- 4: contended remove, exactly one remover per key ----------

fn raceRemoveWorker(ctx: RaceCtx) void {
    raceRemoveBody(ctx) catch bumpFailure(ctx.failures);
}

fn raceRemoveBody(ctx: RaceCtx) !void {
    defer ctx.list.finished() catch bumpFailure(ctx.failures);

    var local_wins: u64 = 0;
    var j: u64 = 0;
    while (j < ctx.n_keys) : (j += 1) {
        const key = (j + ctx.thread_index * 251) % ctx.n_keys;
        if (try ctx.list.remove(key)) local_wins += 1;
    }
    _ = ctx.wins.fetchAdd(local_wins, .monotonic);
}

test "concurrent: every key is removed by exactly one thread" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var list = try SkipList.init(alloc, threaded.io());
    defer list.deinit();

    try list.startEbr(350);
    defer list.stopEbr();

    const n_threads = 8;
    const n_keys: u64 = 5000;

    // prefill from the main thread
    var k: u64 = 0;
    while (k < n_keys) : (k += 1) {
        try std.testing.expect(try list.put(k, k));
    }

    var wins = Atomic(u64).init(0);
    var failures = Atomic(u32).init(0);
    var threads: [n_threads]std.Thread = undefined;

    for (&threads, 0..) |*t, idx| {
        t.* = try std.Thread.spawn(.{}, raceRemoveWorker, .{RaceCtx{
            .list = &list,
            .thread_index = idx,
            .n_keys = n_keys,
            .wins = &wins,
            .failures = &failures,
        }});
    }
    for (&threads) |*t| t.join();

    try std.testing.expectEqual(@as(u32, 0), failures.load(.monotonic));
    try std.testing.expectEqual(n_keys, wins.load(.monotonic));
    try std.testing.expectEqual(@as(usize, 0), try countAndCheckSorted(&list));

    k = 0;
    while (k < n_keys) : (k += 1) {
        try std.testing.expectEqual(@as(?u64, null), list.get(k));
    }

    try list.finished();
}

// ---------- 5: net-count accounting under heavy contention ----------

const ChurnCtx = struct {
    list: *SkipList,
    seed: u64,
    ops: u32,
    max_key: u64,
    puts_ok: *Atomic(u64),
    removes_ok: *Atomic(u64),
    failures: *Atomic(u32),
};

fn churnWorker(ctx: ChurnCtx) void {
    churnBody(ctx) catch bumpFailure(ctx.failures);
}

fn churnBody(ctx: ChurnCtx) !void {
    defer ctx.list.finished() catch bumpFailure(ctx.failures);

    var prng = std.Random.DefaultPrng.init(ctx.seed);
    const rand = prng.random();

    var local_puts: u64 = 0;
    var local_removes: u64 = 0;

    var counter: u32 = 0;
    while (counter < ctx.ops) : (counter += 1) {
        const key = rand.intRangeAtMost(u64, 0, ctx.max_key);
        switch (rand.intRangeAtMost(u8, 0, 2)) {
            0 => if (try ctx.list.put(key, key * 7)) {
                local_puts += 1;
            },
            1 => if (ctx.list.get(key)) |v| {
                if (v != key * 7) return error.WrongValue;
            },
            else => if (try ctx.list.remove(key)) {
                local_removes += 1;
            },
        }
    }

    _ = ctx.puts_ok.fetchAdd(local_puts, .monotonic);
    _ = ctx.removes_ok.fetchAdd(local_removes, .monotonic);
}

// Tiny key range => nearly every op collides with another thread.
// Invariant: final size == successful puts - successful removes.
test "concurrent: high-contention churn conserves element count" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var list = try SkipList.init(alloc, threaded.io());
    defer list.deinit();

    try list.startEbr(350);
    defer list.stopEbr();

    const n_threads = 8;

    var puts_ok = Atomic(u64).init(0);
    var removes_ok = Atomic(u64).init(0);
    var failures = Atomic(u32).init(0);
    var threads: [n_threads]std.Thread = undefined;

    for (&threads, 0..) |*t, idx| {
        t.* = try std.Thread.spawn(.{}, churnWorker, .{ChurnCtx{
            .list = &list,
            .seed = 0xC0FFEE + idx,
            .ops = 200_000,
            .max_key = 255,
            .puts_ok = &puts_ok,
            .removes_ok = &removes_ok,
            .failures = &failures,
        }});
    }
    for (&threads) |*t| t.join();

    try std.testing.expectEqual(@as(u32, 0), failures.load(.monotonic));

    const expected = puts_ok.load(.monotonic) - removes_ok.load(.monotonic);
    try std.testing.expectEqual(@as(usize, @intCast(expected)), try countAndCheckSorted(&list));

    // get() must agree with the iterator for every key in range
    var present: usize = 0;
    var k: u64 = 0;
    while (k <= 255) : (k += 1) {
        if (list.get(k)) |v| {
            try std.testing.expectEqual(k * 7, v);
            present += 1;
        }
    }
    try std.testing.expectEqual(@as(usize, @intCast(expected)), present);

    try list.finished();
}

// ---------- 6: readers racing writers (reclamation safety) ----------

const ReaderCtx = struct {
    list: *SkipList,
    seed: u64,
    max_key: u64,
    stop: *Atomic(bool),
    failures: *Atomic(u32),
};

fn readerWorker(ctx: ReaderCtx) void {
    readerBody(ctx) catch bumpFailure(ctx.failures);
}

fn readerBody(ctx: ReaderCtx) !void {
    defer ctx.list.finished() catch bumpFailure(ctx.failures);

    var prng = std.Random.DefaultPrng.init(ctx.seed);
    const rand = prng.random();

    while (!ctx.stop.load(.acquire)) {
        const key = rand.intRangeAtMost(u64, 0, ctx.max_key);
        if (ctx.list.get(key)) |v| {
            // a freed-and-reused node would show up as a wrong value
            if (v != key * 11) return error.WrongValue;
        }
    }
}

const WriterCtx = struct {
    list: *SkipList,
    seed: u64,
    max_key: u64,
    ops: u32,
    failures: *Atomic(u32),
};

fn writerWorker(ctx: WriterCtx) void {
    writerBody(ctx) catch bumpFailure(ctx.failures);
}

fn writerBody(ctx: WriterCtx) !void {
    defer ctx.list.finished() catch bumpFailure(ctx.failures);

    var prng = std.Random.DefaultPrng.init(ctx.seed);
    const rand = prng.random();

    var counter: u32 = 0;
    while (counter < ctx.ops) : (counter += 1) {
        const key = rand.intRangeAtMost(u64, 0, ctx.max_key);
        if (rand.boolean()) {
            _ = try ctx.list.put(key, key * 11);
        } else {
            _ = try ctx.list.remove(key);
        }
    }
}

test "concurrent: readers never observe freed or wrong nodes while writers churn" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var list = try SkipList.init(alloc, threaded.io());
    defer list.deinit();

    // aggressive advance interval so retired nodes are actually freed mid-run
    try list.startEbr(50);
    defer list.stopEbr();

    const n_writers = 4;
    const n_readers = 4;
    const max_key: u64 = 1000;

    var stop = Atomic(bool).init(false);
    var failures = Atomic(u32).init(0);

    var writers: [n_writers]std.Thread = undefined;
    var readers: [n_readers]std.Thread = undefined;

    for (&readers, 0..) |*t, idx| {
        t.* = try std.Thread.spawn(.{}, readerWorker, .{ReaderCtx{
            .list = &list,
            .seed = 0xBEEF + idx,
            .max_key = max_key,
            .stop = &stop,
            .failures = &failures,
        }});
    }
    for (&writers, 0..) |*t, idx| {
        t.* = try std.Thread.spawn(.{}, writerWorker, .{WriterCtx{
            .list = &list,
            .seed = 0xF00D + idx,
            .max_key = max_key,
            .ops = 150_000,
            .failures = &failures,
        }});
    }

    for (&writers) |*t| t.join();
    stop.store(true, .release);
    for (&readers) |*t| t.join();

    try std.testing.expectEqual(@as(u32, 0), failures.load(.monotonic));
    _ = try countAndCheckSorted(&list);
    try list.finished();
}

// ---------- 7: range iterators scanning while writers churn ----------

const IterKind = enum { lower, upper, ranged };

const scan_max_key: u64 = 1000;

// Keys that are multiples of 10 are "stable": prefilled and never touched by
// writers. A weakly consistent iterator must still yield every stable key
// inside its bounds, because those nodes are linked before the scan starts
// and never removed.
// Writers only touch keys where key % 10 != 0.

fn expectedStable(lo: u64, hi: u64) u64 {
    if (lo > scan_max_key or hi < lo) return 0;
    const first = (lo + 9) / 10;
    const last = @min(hi, scan_max_key) / 10;
    if (last < first) return 0;
    return last - first + 1;
}

/// Drains (or partially drains) an iterator, checking bounds, strict ordering
/// and value integrity. Counts the stable keys it sees.
fn drainChecked(it: anytype, lo: u64, hi: u64, partial: bool, stable_seen: *u64) !void {
    var prior: ?u64 = null;
    var n: u64 = 0;
    while (it.next()) |e| {
        if (e.key < lo or e.key > hi) return error.OutOfBounds;
        if (prior) |p| {
            if (e.key <= p) return error.NotStrictlyAscending;
        }
        if (e.value != e.key * 11) return error.WrongValue;
        prior = e.key;
        if (e.key % 10 == 0) stable_seen.* += 1;
        n += 1;
        if (partial and n >= 5) break; // abandon; deinit must release the epoch
    }
}

const ScanCtx = struct {
    list: *SkipList,
    kind: IterKind,
    seed: u64,
    stop: *Atomic(bool),
    scans: *Atomic(u64),
    failures: *Atomic(u32),
};

fn scanWorker(ctx: ScanCtx) void {
    scanBody(ctx) catch bumpFailure(ctx.failures);
}

fn scanBody(ctx: ScanCtx) !void {
    defer ctx.list.finished() catch bumpFailure(ctx.failures);

    var prng = std.Random.DefaultPrng.init(ctx.seed);
    const rand = prng.random();

    var local_scans: u64 = 0;
    defer _ = ctx.scans.fetchAdd(local_scans, .monotonic);

    while (!ctx.stop.load(.acquire)) {
        var lo = rand.intRangeAtMost(u64, 0, scan_max_key + 50);
        var hi = lo + rand.intRangeAtMost(u64, 0, scan_max_key);
        if (ctx.kind == .lower) hi = std.math.maxInt(u64);
        if (ctx.kind == .upper) {
            lo = 0;
            hi = rand.intRangeAtMost(u64, 0, scan_max_key + 50);
        }

        const partial = rand.intRangeAtMost(u8, 0, 7) == 0;
        var stable_seen: u64 = 0;

        switch (ctx.kind) {
            .lower => {
                var it = try ctx.list.lowerBoundIterator(lo);
                defer it.deinit();
                try drainChecked(&it, lo, hi, partial, &stable_seen);
            },
            .upper => {
                var it = try ctx.list.upperBoundIterator(hi);
                defer it.deinit();
                try drainChecked(&it, lo, hi, partial, &stable_seen);
            },
            .ranged => {
                var it = try ctx.list.rangedIterator(lo, hi);
                defer it.deinit();
                try drainChecked(&it, lo, hi, partial, &stable_seen);
            },
        }

        if (!partial and stable_seen != expectedStable(lo, hi)) {
            return error.MissingStableKey;
        }
        local_scans += 1;
    }
}

const ScanWriterCtx = struct {
    list: *SkipList,
    seed: u64,
    ops: u32,
    failures: *Atomic(u32),
};

fn scanWriterWorker(ctx: ScanWriterCtx) void {
    scanWriterBody(ctx) catch bumpFailure(ctx.failures);
}

fn scanWriterBody(ctx: ScanWriterCtx) !void {
    defer ctx.list.finished() catch bumpFailure(ctx.failures);

    var prng = std.Random.DefaultPrng.init(ctx.seed);
    const rand = prng.random();

    var counter: u32 = 0;
    while (counter < ctx.ops) : (counter += 1) {
        var key = rand.intRangeAtMost(u64, 0, scan_max_key);
        if (key % 10 == 0) key += 1; // never touch stable keys

        if (rand.boolean()) {
            _ = try ctx.list.put(key, key * 11);
        } else {
            _ = try ctx.list.remove(key);
        }
    }
}

fn runIteratorScan(kind: IterKind) !void {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var list = try SkipList.init(alloc, threaded.io());
    defer list.deinit();

    try list.startEbr(50);
    defer list.stopEbr();

    // prefill the stable keys from the main thread
    var k: u64 = 0;
    while (k <= scan_max_key) : (k += 10) {
        try std.testing.expect(try list.put(k, k * 11));
    }

    const n_writers = 4;
    const n_scanners = 4;

    var stop = Atomic(bool).init(false);
    var scans = Atomic(u64).init(0);
    var failures = Atomic(u32).init(0);

    var writers: [n_writers]std.Thread = undefined;
    var scanners: [n_scanners]std.Thread = undefined;

    for (&scanners, 0..) |*t, idx| {
        t.* = try std.Thread.spawn(.{}, scanWorker, .{ScanCtx{
            .list = &list,
            .kind = kind,
            .seed = 0x5CA9 + idx,
            .stop = &stop,
            .scans = &scans,
            .failures = &failures,
        }});
    }
    for (&writers, 0..) |*t, idx| {
        t.* = try std.Thread.spawn(.{}, scanWriterWorker, .{ScanWriterCtx{
            .list = &list,
            .seed = 0xD1CE + idx,
            .ops = 100_000,
            .failures = &failures,
        }});
    }

    for (&writers) |*t| t.join();
    stop.store(true, .release);
    for (&scanners) |*t| t.join();

    try std.testing.expectEqual(@as(u32, 0), failures.load(.monotonic));
    try std.testing.expect(scans.load(.monotonic) > 0);

    // every stable key must have survived the whole run
    k = 0;
    while (k <= scan_max_key) : (k += 10) {
        try std.testing.expectEqual(@as(?u64, k * 11), list.get(k));
    }

    _ = try countAndCheckSorted(&list);
    try list.finished();
}

test "concurrent: lowerBoundIterator stays ordered and above its bound under churn" {
    try runIteratorScan(.lower);
}

test "concurrent: upperBoundIterator stays ordered and below its bound under churn" {
    try runIteratorScan(.upper);
}

test "concurrent: ragnedIterator stays ordered and inside both bounds under churn" {
    try runIteratorScan(.ranged);
}
