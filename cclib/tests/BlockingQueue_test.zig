const bq = @import("../concurrent_structures/BlockingQueue.zig").LinkedBlockingQueue;
const std = @import("std");
const testing = std.testing;
const io = std.Io;


//ALL THE TESTS HERE. Remember we are using zig 0.16.0 so tests must be written with the 0.16.0 testing api and use testing allocator always, and we will use io.threaded for this

// Tests for the blocking half of LinkedBlockingQueue (add / take).
//
// NOTE: `io` above is the std.Io namespace, and Zig does not allow locals to shadow
// file level declarations, so every Io *instance* in this file is called `tio`.
//
// Cleanup order: the queue's deinit is not thread safe, so in every test it is the
// last thing that runs, after every task has been joined or cancelled. Defers run in
// reverse order, which is why `threaded.deinit()` and `q.deinit()` are registered first.
//
// Anything that could block forever runs on its own concurrent task and is watched by the
// test body. If the queue stalls the test fails with a message instead of hanging, and the
// deferred `cancel` calls unblock the stuck tasks so cleanup can still run.

const Atomic = std.atomic.Value;
const Queue = bq(u64);

/// How long a "this call must still be blocked" check waits before asserting.
const settle_ms: i64 = 150;
/// Upper bound for small tests that are expected to finish almost instantly.
const small_timeout_ms: usize = 5_000;
/// Upper bound for the high-volume tests.
const stress_timeout_ms: usize = 60_000;

const max_producers = 16;

// ---------------------------------------------------------------------------
// helpers
// ---------------------------------------------------------------------------

fn sleepMs(tio: std.Io, ms: i64) void {
    tio.sleep(.fromMilliseconds(ms), .awake) catch {};
}

/// Polls until `counter >= target`. Returns false if `timeout_ms` passes first.
fn waitUntil(tio: std.Io, counter: *const Atomic(usize), target: usize, timeout_ms: usize) bool {
    var waited: usize = 0;
    while (counter.load(.acquire) < target) {
        if (waited >= timeout_ms) return false;
        sleepMs(tio, 2);
        waited += 2;
    }
    return true;
}

/// Shared progress counters for the small one-shot tasks.
const Ctl = struct {
    started: Atomic(usize) = .init(0),
    finished: Atomic(usize) = .init(0),
    errors: Atomic(usize) = .init(0),
};

fn addOne(q: *Queue, value: u64, ctl: *Ctl) void {
    _ = ctl.started.fetchAdd(1, .acq_rel);
    q.add(value) catch {
        _ = ctl.errors.fetchAdd(1, .acq_rel);
    };
    _ = ctl.finished.fetchAdd(1, .acq_rel);
}

fn takeOne(q: *Queue, out: *Atomic(u64), ctl: *Ctl) void {
    _ = ctl.started.fetchAdd(1, .acq_rel);
    if (q.take()) |v| {
        out.store(v, .release);
    } else |_| {
        _ = ctl.errors.fetchAdd(1, .acq_rel);
    }
    _ = ctl.finished.fetchAdd(1, .acq_rel);
}

// ---------------------------------------------------------------------------
// single threaded behaviour
// ---------------------------------------------------------------------------

test "every added element is taken, in FIFO order, across segment boundaries" {
    var threaded: io.Threaded = .init(testing.allocator, .{});
    defer threaded.deinit();
    const tio = threaded.io();

    // Segments hold 256 elements, so 1000 spans four of them.
    const n = 1000;
    var q = try Queue.init(n, testing.allocator, tio);
    defer q.deinit();

    for (0..n) |i| try q.add(i);
    try testing.expectEqual(@as(usize, n), q.size.load(.acquire));

    for (0..n) |i| try testing.expectEqual(@as(u64, i), try q.take());
    try testing.expectEqual(@as(usize, 0), q.size.load(.acquire));
}

fn fillDrainRounds(capacity: usize, rounds: usize) !void {
    var threaded: io.Threaded = .init(testing.allocator, .{});
    defer threaded.deinit();
    const tio = threaded.io();

    var q = try Queue.init(capacity, testing.allocator, tio);
    defer q.deinit();

    var next_add: u64 = 0;
    var next_take: u64 = 0;
    for (0..rounds) |_| {
        for (0..capacity) |_| {
            try q.add(next_add);
            next_add += 1;
        }
        for (0..capacity) |_| {
            try testing.expectEqual(next_take, try q.take());
            next_take += 1;
        }
    }
    try testing.expectEqual(next_add, next_take);
    try testing.expectEqual(@as(usize, 0), q.size.load(.acquire));
}

test "repeatedly filling and draining a small queue crosses segment boundaries cleanly" {
    // 256 is the segment size: 255/256/257 hit "head exactly at the end of a segment"
    // and the "one off" cases for the exhausted -> next segment hop.
    for ([_]usize{ 1, 2, 3, 7, 255, 256, 257 }) |capacity| {
        try fillDrainRounds(capacity, 2000 / capacity + 3);
    }
}

// ---------------------------------------------------------------------------
// blocking behaviour
// ---------------------------------------------------------------------------

test "add blocks while the queue is full and completes once a slot frees up" {
    var threaded: io.Threaded = .init(testing.allocator, .{});
    defer threaded.deinit();
    const tio = threaded.io();

    var q = try Queue.init(2, testing.allocator, tio);
    defer q.deinit();
    try q.add(1);
    try q.add(2);

    var ctl: Ctl = .{};
    var producer = try tio.concurrent(addOne, .{ &q, @as(u64, 3), &ctl });
    defer producer.cancel(tio);

    // Wait for the task to actually start, then give it time to (wrongly) finish.
    try testing.expect(waitUntil(tio, &ctl.started, 1, small_timeout_ms));
    sleepMs(tio, settle_ms);
    try testing.expectEqual(@as(usize, 0), ctl.finished.load(.acquire));
    try testing.expectEqual(@as(usize, 2), q.size.load(.acquire));

    // Freeing one slot must release the blocked add.
    try testing.expectEqual(@as(u64, 1), try q.take());
    try testing.expect(waitUntil(tio, &ctl.finished, 1, small_timeout_ms));
    producer.await(tio);
    try testing.expectEqual(@as(usize, 0), ctl.errors.load(.acquire));

    // The blocked element was really appended, behind the existing ones.
    try testing.expectEqual(@as(u64, 2), try q.take());
    try testing.expectEqual(@as(u64, 3), try q.take());
    try testing.expectEqual(@as(usize, 0), q.size.load(.acquire));
}

test "take blocks while the queue is empty and returns the element once one is added" {
    var threaded: io.Threaded = .init(testing.allocator, .{});
    defer threaded.deinit();
    const tio = threaded.io();

    var q = try Queue.init(4, testing.allocator, tio);
    defer q.deinit();

    var ctl: Ctl = .{};
    var out: Atomic(u64) = .init(0);
    var consumer = try tio.concurrent(takeOne, .{ &q, &out, &ctl });
    defer consumer.cancel(tio);

    try testing.expect(waitUntil(tio, &ctl.started, 1, small_timeout_ms));
    sleepMs(tio, settle_ms);
    try testing.expectEqual(@as(usize, 0), ctl.finished.load(.acquire));

    try q.add(42);
    try testing.expect(waitUntil(tio, &ctl.finished, 1, small_timeout_ms));
    consumer.await(tio);
    try testing.expectEqual(@as(usize, 0), ctl.errors.load(.acquire));
    try testing.expectEqual(@as(u64, 42), out.load(.acquire));
    try testing.expectEqual(@as(usize, 0), q.size.load(.acquire));
}

test "every one of several blocked consumers is released by a burst of adds" {
    var threaded: io.Threaded = .init(testing.allocator, .{});
    defer threaded.deinit();
    const tio = threaded.io();

    const waiters = 4;
    var q = try Queue.init(16, testing.allocator, tio);
    defer q.deinit();

    var ctl: Ctl = .{};
    var outs: [waiters]Atomic(u64) = undefined;
    for (&outs) |*o| o.* = .init(0);

    var futs: [waiters]io.Future(void) = undefined;
    var spawned: usize = 0;
    defer for (futs[0..spawned]) |*f| f.cancel(tio);
    for (&outs) |*o| {
        futs[spawned] = try tio.concurrent(takeOne, .{ &q, o, &ctl });
        spawned += 1;
    }

    try testing.expect(waitUntil(tio, &ctl.started, waiters, small_timeout_ms));
    sleepMs(tio, settle_ms);
    try testing.expectEqual(@as(usize, 0), ctl.finished.load(.acquire));

    // Back to back, so only the first add sees an empty queue.
    for (0..waiters) |i| try q.add(100 + i);

    if (!waitUntil(tio, &ctl.finished, waiters, small_timeout_ms)) {
        std.debug.print(
            "STALL: only {d}/{d} blocked consumers woke up; size={d}\n",
            .{ ctl.finished.load(.acquire), @as(usize, waiters), q.size.load(.acquire) },
        );
        return error.BlockedConsumerNeverWoke;
    }
    try testing.expectEqual(@as(usize, 0), ctl.errors.load(.acquire));

    var vals: [waiters]u64 = undefined;
    for (&vals, &outs) |*v, *o| v.* = o.load(.acquire);
    std.mem.sort(u64, &vals, {}, std.sort.asc(u64));
    try testing.expectEqualSlices(u64, &.{ 100, 101, 102, 103 }, &vals);
}

test "every one of several blocked producers is released by a burst of takes" {
    var threaded: io.Threaded = .init(testing.allocator, .{});
    defer threaded.deinit();
    const tio = threaded.io();

    const waiters = 3;
    var q = try Queue.init(waiters, testing.allocator, tio);
    defer q.deinit();
    for (0..waiters) |i| try q.add(i); // full

    var ctl: Ctl = .{};
    var futs: [waiters]io.Future(void) = undefined;
    var spawned: usize = 0;
    defer for (futs[0..spawned]) |*f| f.cancel(tio);
    for (0..waiters) |i| {
        futs[spawned] = try tio.concurrent(addOne, .{ &q, @as(u64, 10 + i), &ctl });
        spawned += 1;
    }

    try testing.expect(waitUntil(tio, &ctl.started, waiters, small_timeout_ms));
    sleepMs(tio, settle_ms);
    try testing.expectEqual(@as(usize, 0), ctl.finished.load(.acquire));

    // Back to back, so only the first take sees a full queue.
    for (0..waiters) |i| try testing.expectEqual(@as(u64, i), try q.take());

    if (!waitUntil(tio, &ctl.finished, waiters, small_timeout_ms)) {
        std.debug.print(
            "STALL: only {d}/{d} blocked producers woke up; size={d}\n",
            .{ ctl.finished.load(.acquire), @as(usize, waiters), q.size.load(.acquire) },
        );
        return error.BlockedProducerNeverWoke;
    }
    try testing.expectEqual(@as(usize, 0), ctl.errors.load(.acquire));

    var vals: [waiters]u64 = undefined;
    for (&vals) |*v| v.* = try q.take();
    std.mem.sort(u64, &vals, {}, std.sort.asc(u64));
    try testing.expectEqualSlices(u64, &.{ 10, 11, 12 }, &vals);
}

// ---------------------------------------------------------------------------
// one producer / one consumer with tiny capacities
//
// With capacity 1..3 the two sides hand off constantly, so the consumer keeps
// racing the producer at the end of segments. A take that wrongly sees an
// empty / unlinked segment would hit the panics in `take`, which kills the
// test binary; any wrong or reordered value is reported as an error.
// ---------------------------------------------------------------------------

fn seqProducer(q: *Queue, count: u64, ctl: *Ctl) void {
    _ = ctl.started.fetchAdd(1, .acq_rel);
    var i: u64 = 0;
    while (i < count) : (i += 1) {
        q.add(i) catch {
            _ = ctl.errors.fetchAdd(1, .acq_rel);
            break;
        };
    }
    _ = ctl.finished.fetchAdd(1, .acq_rel);
}

fn seqConsumer(q: *Queue, count: u64, ctl: *Ctl) void {
    _ = ctl.started.fetchAdd(1, .acq_rel);
    var i: u64 = 0;
    while (i < count) : (i += 1) {
        const v = q.take() catch {
            _ = ctl.errors.fetchAdd(1, .acq_rel);
            break;
        };
        if (v != i) _ = ctl.errors.fetchAdd(1, .acq_rel);
    }
    _ = ctl.finished.fetchAdd(1, .acq_rel);
}

fn runSpsc(capacity: usize, count: u64) !void {
    var threaded: io.Threaded = .init(testing.allocator, .{});
    defer threaded.deinit();
    const tio = threaded.io();

    var q = try Queue.init(capacity, testing.allocator, tio);
    defer q.deinit();

    var ctl: Ctl = .{};
    var consumer = try tio.concurrent(seqConsumer, .{ &q, count, &ctl });
    defer consumer.cancel(tio);
    var producer = try tio.concurrent(seqProducer, .{ &q, count, &ctl });
    defer producer.cancel(tio);

    if (!waitUntil(tio, &ctl.finished, 2, stress_timeout_ms)) {
        std.debug.print(
            "STALL (capacity {d}): finished={d}/2 size={d}\n",
            .{ capacity, ctl.finished.load(.acquire), q.size.load(.acquire) },
        );
        return error.QueueStalled;
    }
    try testing.expectEqual(@as(usize, 0), ctl.errors.load(.acquire));
    try testing.expectEqual(@as(usize, 0), q.size.load(.acquire));
}

test "one producer and one consumer hand off correctly with tiny capacities" {
    for ([_]usize{ 1, 2, 3, 255, 256, 257 }) |capacity| {
        try runSpsc(capacity, 20_000);
    }
}

// ---------------------------------------------------------------------------
// high volume: many producers and consumers at once
//
// Producer `p` adds the unique values p * per_producer + [0, per_producer).
// Consumers record every value they take in `seen`. Afterwards every value in
// [0, total) must have been taken exactly once: nothing lost, nothing
// duplicated, nothing invented. Each consumer also checks that the values it
// sees from any single producer arrive in increasing order (FIFO per producer).
// ---------------------------------------------------------------------------

const Stress = struct {
    q: *Queue,
    per_producer: u64,
    total: u64,
    seen: []Atomic(u32),

    finished: Atomic(usize) = .init(0),
    added: Atomic(u64) = .init(0),
    taken: Atomic(u64) = .init(0),
    add_failures: Atomic(usize) = .init(0),
    take_failures: Atomic(usize) = .init(0),
    out_of_range: Atomic(usize) = .init(0),
    order_violations: Atomic(usize) = .init(0),
};

fn stressProducer(s: *Stress, id: usize) void {
    const base = @as(u64, id) * s.per_producer;
    var i: u64 = 0;
    while (i < s.per_producer) : (i += 1) {
        s.q.add(base + i) catch {
            _ = s.add_failures.fetchAdd(1, .monotonic);
            break;
        };
        _ = s.added.fetchAdd(1, .monotonic);
    }
    _ = s.finished.fetchAdd(1, .acq_rel);
}

fn stressConsumer(s: *Stress, quota: u64) void {
    var last: [max_producers]i64 = @splat(-1);
    var n: u64 = 0;
    while (n < quota) : (n += 1) {
        const v = s.q.take() catch {
            _ = s.take_failures.fetchAdd(1, .monotonic);
            break;
        };
        _ = s.taken.fetchAdd(1, .monotonic);

        if (v >= s.total) {
            _ = s.out_of_range.fetchAdd(1, .monotonic);
            continue;
        }
        _ = s.seen[@intCast(v)].fetchAdd(1, .monotonic);

        const producer: usize = @intCast(v / s.per_producer);
        const index: i64 = @intCast(v % s.per_producer);
        if (index <= last[producer]) _ = s.order_violations.fetchAdd(1, .monotonic);
        last[producer] = index;
    }
    _ = s.finished.fetchAdd(1, .acq_rel);
}

fn runStress(producers: usize, consumers: usize, per_producer: u64, capacity: usize) !void {
    std.debug.assert(producers <= max_producers);

    var threaded: io.Threaded = .init(testing.allocator, .{});
    defer threaded.deinit();
    const tio = threaded.io();

    const total: u64 = per_producer * producers;

    var q = try Queue.init(capacity, testing.allocator, tio);
    defer q.deinit(); // registered before the tasks, so it runs after they are joined

    const seen = try testing.allocator.alloc(Atomic(u32), @intCast(total));
    defer testing.allocator.free(seen);
    for (seen) |*c| c.* = .init(0);

    var s: Stress = .{
        .q = &q,
        .per_producer = per_producer,
        .total = total,
        .seen = seen,
    };

    const futs = try testing.allocator.alloc(io.Future(void), producers + consumers);
    defer testing.allocator.free(futs);
    var spawned: usize = 0;
    // Runs before the frees above: joins finished tasks and, after a stall,
    // cancels the blocked ones so `add`/`take` return error.Canceled.
    defer for (futs[0..spawned]) |*f| f.cancel(tio);

    // Consumers split `total` exactly; the first `total % consumers` take one extra.
    const consumers64: u64 = consumers;
    for (0..consumers) |c| {
        const quota = total / consumers64 + @intFromBool(c < total % consumers64);
        futs[spawned] = try tio.concurrent(stressConsumer, .{ &s, quota });
        spawned += 1;
    }
    for (0..producers) |p| {
        futs[spawned] = try tio.concurrent(stressProducer, .{ &s, p });
        spawned += 1;
    }

    if (!waitUntil(tio, &s.finished, producers + consumers, stress_timeout_ms)) {
        std.debug.print(
            "STALL ({d}P/{d}C, capacity {d}): finished={d}/{d} added={d}/{d} taken={d}/{d} size={d}\n",
            .{
                producers,                 consumers,               capacity,
                s.finished.load(.acquire), producers + consumers,
                s.added.load(.acquire),    total,
                s.taken.load(.acquire),    total,
                q.size.load(.acquire),
            },
        );
        return error.QueueStalled;
    }

    // add never fails, take never fails, nothing outside the added set shows up.
    try testing.expectEqual(@as(usize, 0), s.add_failures.load(.acquire));
    try testing.expectEqual(@as(usize, 0), s.take_failures.load(.acquire));
    try testing.expectEqual(@as(usize, 0), s.out_of_range.load(.acquire));
    try testing.expectEqual(@as(usize, 0), s.order_violations.load(.acquire));

    // Every add succeeded and every added element was taken.
    try testing.expectEqual(total, s.added.load(.acquire));
    try testing.expectEqual(total, s.taken.load(.acquire));

    // ...exactly once each.
    for (seen, 0..) |*c, v| {
        const times = c.load(.acquire);
        if (times != 1) {
            std.debug.print("value {d} was taken {d} times (expected 1)\n", .{ v, times });
            return error.ElementLostOrDuplicated;
        }
    }

    try testing.expectEqual(@as(usize, 0), q.size.load(.acquire));
}

test "stress: 4 producers, 4 consumers, tiny capacity" {
    try runStress(4, 4, 25_000, 4);
}

test "stress: many producers, few consumers" {
    try runStress(8, 2, 10_000, 16);
}

test "stress: few producers, many consumers" {
    try runStress(2, 8, 50_000, 16);
}

test "stress: capacity 1 constant handoff" {
    try runStress(3, 3, 10_000, 1);
}

test "stress: uneven counts so consumer quotas have a remainder" {
    try runStress(5, 3, 7_777, 64);
}

test "stress: capacity larger than the workload spans hundreds of segments" {
    try runStress(4, 4, 50_000, 1 << 20);
}