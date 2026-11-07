// ============================================================================
// Semaphore tests (Zig 0.16.0)
// Append this to the BOTTOM of your Semaphore file. It must live in the same
// file because the tests use the private `tryAcquirePermits` and `err`.
// `std` and `Timeout` are already imported at the top of that file.
//
// The only spots that touch APIs I could not verify without the toolchain are
// the helpers in the "test helpers" section plus `MS` and `std.testing.io`.
// If something fails to compile, it should be one of those.
// ============================================================================

const std = @import("std");
const Timeout = @import("../primitives/TimeOutClock.zig").TimeOutClock;
const Semaphore = @import("../primitives/Semaphore.zig").Semaphore;
const CyclicBarrier = @import("../primitives/CyclicBarrier.zig").CyclicBarrier;

const testing = std.testing;
const io = testing.io;

/// Adjust to the real variant name in your Timeout.TimeUnit enum.
const MS = Timeout.TimeUnit.milliseconds;

const ns_per_ms: u64 = std.time.ns_per_ms;
/// A timeout must never fire meaningfully early...
const LOWER_TOLERANCE_MS: u64 = 1;
/// ...and must fire reasonably close to the requested time. Tighten on a quiet
/// machine, loosen if CI is noisy.
const UPPER_TOLERANCE_MS: u64 = 50;

// ----------------------------------------------------------------------------
// test helpers
// ----------------------------------------------------------------------------

fn nowNs() i96 {
    return std.Io.Timestamp.now(io, .awake).nanoseconds;
}

fn sinceNs(start: i96) u64 {
    return @intCast(nowNs() - start);
}

fn sleepMs(ms: i64) void {
    io.sleep(.fromMilliseconds(ms), .awake) catch {};
}

fn expectElapsedNear(elapsed_ns: u64, timeout_ms: u64) !void {
    const lo = (timeout_ms -| LOWER_TOLERANCE_MS) * ns_per_ms;
    const hi = (timeout_ms + UPPER_TOLERANCE_MS) * ns_per_ms;
    if (elapsed_ns < lo or elapsed_ns > hi) {
        std.debug.print(
            "\ntimeout {d}ms: elapsed {d:.3}ms (allowed {d}..{d}ms)\n",
            .{
                timeout_ms,
                @as(f64, @floatFromInt(elapsed_ns)) / 1e6,
                timeout_ms -| LOWER_TOLERANCE_MS,
                timeout_ms + UPPER_TOLERANCE_MS,
            },
        );
        return error.TimeoutOutOfBounds;
    }
}

// ----------------------------------------------------------------------------
// single threaded
// ----------------------------------------------------------------------------

test "init sets available permits" {
    var s = Semaphore.init(5);
    try testing.expectEqual(@as(u32, 5), s.currentAvailablePermits());
}

test "acquire and release adjust the permit count" {
    var s = Semaphore.init(3);

    try s.acquire(io, 2);
    try testing.expectEqual(@as(u32, 1), s.currentAvailablePermits());

    s.release(io, 2);
    try testing.expectEqual(@as(u32, 3), s.currentAvailablePermits());
}

test "acquire of zero permits never blocks" {
    var s = Semaphore.init(0);
    try s.acquire(io, 0);
    try testing.expectEqual(@as(u32, 0), s.currentAvailablePermits());
}

test "acquire of exactly all permits succeeds" {
    var s = Semaphore.init(4);
    try s.acquire(io, 4);
    try testing.expectEqual(@as(u32, 0), s.currentAvailablePermits());
}

test "acquireNoInterrupt succeeds immediately when permits are available" {
    var s = Semaphore.init(2);
    s.acquireNoInterrupt(io, 2);
    try testing.expectEqual(@as(u32, 0), s.currentAvailablePermits());
}

test "release saturates at u32 max instead of wrapping" {
    var s = Semaphore.init(std.math.maxInt(u32) - 1);
    s.release(io, 10);
    try testing.expectEqual(@as(u32, std.math.maxInt(u32)), s.currentAvailablePermits());
}

test "tryAcquirePermits returns observed count when insufficient and does not consume" {
    var s = Semaphore.init(2);

    try testing.expectEqual(@as(?u32, 2), s.tryAcquirePermits(3));
    try testing.expectEqual(@as(u32, 2), s.currentAvailablePermits());

    try testing.expectEqual(@as(?u32, null), s.tryAcquirePermits(2));
    try testing.expectEqual(@as(u32, 0), s.currentAvailablePermits());
}

test "acquireWithTimeout succeeds immediately when permits are available" {
    var s = Semaphore.init(2);

    const start = nowNs();
    try s.acquireWithTimeout(io, 2, 500, MS);
    const elapsed = sinceNs(start);

    try testing.expect(elapsed < UPPER_TOLERANCE_MS * ns_per_ms);
    try testing.expectEqual(@as(u32, 0), s.currentAvailablePermits());
}

test "acquireWithTimeout with zero timeout succeeds when permits are available" {

    var s = Semaphore.init(1);
    try s.acquireWithTimeout(io, 1, 0, MS);
    try testing.expectEqual(@as(u32, 0), s.currentAvailablePermits());
}

test "acquireWithTimeout with zero timeout fails fast when no permits" {
    var s = Semaphore.init(0);

    const start = nowNs();
    try testing.expectError(error.timedoutException, s.acquireWithTimeout(io, 1, 0, MS));
    try testing.expect(sinceNs(start) < UPPER_TOLERANCE_MS * ns_per_ms);
}

test "acquireWithTimeout times out close to the requested duration" {
    const timeouts_ms = [_]usize{ 20, 50, 100, 250 };

    for (timeouts_ms) |t| {
        var s = Semaphore.init(0);

        const start = nowNs();
        try testing.expectError(error.timedoutException, s.acquireWithTimeout(io, 1, t, MS));
        const elapsed = sinceNs(start);

        try expectElapsedNear(elapsed, t);
    }
}

test "acquireWithTimeout failure does not consume permits" {
    var s = Semaphore.init(1);

    // asks for more than is available -> must time out
    try testing.expectError(error.timedoutException, s.acquireWithTimeout(io, 2, 60, MS));
    try testing.expectEqual(@as(u32, 1), s.currentAvailablePermits());

    // the permit that was there is still usable
    try s.acquire(io, 1);
    try testing.expectEqual(@as(u32, 0), s.currentAvailablePermits());
}

// ----------------------------------------------------------------------------
// multi threaded
// ----------------------------------------------------------------------------

const BlockCtx = struct {
    sem: *Semaphore,
    n: u32,
    done: std.atomic.Value(bool) = .init(false),
};

fn blockedAcquireWorker(ctx: *BlockCtx) void {
    ctx.sem.acquire(io, ctx.n) catch return;
    ctx.done.store(true, .release);
}

test "mt: blocked acquire waits until a release arrives" {
    var s = Semaphore.init(0);
    var ctx = BlockCtx{ .sem = &s, .n = 1 };

    const t = try std.Thread.spawn(.{}, blockedAcquireWorker, .{&ctx});
    errdefer {
        s.release(io, 1);
        t.join();
    }

    sleepMs(50);
    try testing.expect(!ctx.done.load(.acquire)); // still blocked

    s.release(io, 1);
    t.join();

    try testing.expect(ctx.done.load(.acquire));
    try testing.expectEqual(@as(u32, 0), s.currentAvailablePermits());
}

test "mt: multi-permit acquire only proceeds once enough permits exist" {
    var s = Semaphore.init(0);
    var ctx = BlockCtx{ .sem = &s, .n = 3 };

    const t = try std.Thread.spawn(.{}, blockedAcquireWorker, .{&ctx});
    errdefer {
        s.release(io, 3);
        t.join();
    }

    s.release(io, 1);
    sleepMs(30);
    try testing.expect(!ctx.done.load(.acquire));

    s.release(io, 1);
    sleepMs(30);
    try testing.expect(!ctx.done.load(.acquire));

    s.release(io, 1);
    t.join();

    try testing.expect(ctx.done.load(.acquire));
    try testing.expectEqual(@as(u32, 0), s.currentAvailablePermits());
}

const MutexCtx = struct {
    sem: *Semaphore,
    iters: usize,
    counter: u64 = 0, // deliberately NOT atomic: protected only by the semaphore
    inside: std.atomic.Value(u32) = .init(0),
    violations: std.atomic.Value(u32) = .init(0),
};

fn mutexWorker(ctx: *MutexCtx) void {
    var i: usize = 0;
    while (i < ctx.iters) : (i += 1) {
        ctx.sem.acquire(io, 1) catch return;
        if (ctx.inside.fetchAdd(1, .acq_rel) != 0) {
            _ = ctx.violations.fetchAdd(1, .monotonic);
        }
        ctx.counter += 1;
        _ = ctx.inside.fetchSub(1, .acq_rel);
        ctx.sem.release(io, 1);
    }
}

test "mt: semaphore with one permit gives mutual exclusion" {
    const n_threads = 8;
    const iters = 2000;

    var s = Semaphore.init(1);
    var ctx = MutexCtx{ .sem = &s, .iters = iters };

    var threads: [n_threads]std.Thread = undefined;
    for (&threads) |*t| t.* = try std.Thread.spawn(.{}, mutexWorker, .{&ctx});
    for (threads) |t| t.join();

    try testing.expectEqual(@as(u32, 0), ctx.violations.load(.acquire));
    try testing.expectEqual(@as(u64, n_threads * iters), ctx.counter);
    try testing.expectEqual(@as(u32, 1), s.currentAvailablePermits());
}

const BoundCtx = struct {
    sem: *Semaphore,
    current: std.atomic.Value(u32) = .init(0),
    max_seen: std.atomic.Value(u32) = .init(0),
};

fn boundedWorker(ctx: *BoundCtx) void {
    var i: usize = 0;
    while (i < 5) : (i += 1) {
        ctx.sem.acquire(io, 1) catch return;
        const now = ctx.current.fetchAdd(1, .acq_rel) + 1;
        _ = ctx.max_seen.fetchMax(now, .acq_rel);
        sleepMs(2);
        _ = ctx.current.fetchSub(1, .acq_rel);
        ctx.sem.release(io, 1);
    }
}

test "mt: concurrency never exceeds the permit count" {
    const limit = 3;
    var s = Semaphore.init(limit);
    var ctx = BoundCtx{ .sem = &s };

    var threads: [10]std.Thread = undefined;
    for (&threads) |*t| t.* = try std.Thread.spawn(.{}, boundedWorker, .{&ctx});
    for (threads) |t| t.join();

    const max_seen = ctx.max_seen.load(.acquire);
    try testing.expect(max_seen <= limit);
    try testing.expect(max_seen >= 2); // sanity: threads really did overlap
    try testing.expectEqual(@as(u32, limit), s.currentAvailablePermits());
}

const TimeoutCtx = struct {
    sem: *Semaphore,
    n: u32,
    timeout_ms: usize,
    acquired: std.atomic.Value(bool) = .init(false),
    timed_out: std.atomic.Value(bool) = .init(false),
    elapsed_ns: u64 = 0, // written by the worker, read only after join
};

fn timeoutWorker(ctx: *TimeoutCtx) void {
    const start = nowNs();
    if (ctx.sem.acquireWithTimeout(io, ctx.n, ctx.timeout_ms, MS)) |_| {
        ctx.acquired.store(true, .release);
    } else |_| {
        ctx.timed_out.store(true, .release);
    }
    ctx.elapsed_ns = sinceNs(start);
}

test "mt: timed acquire returns early when a release arrives" {
    var s = Semaphore.init(0);
    var ctx = TimeoutCtx{ .sem = &s, .n = 1, .timeout_ms = 2000 };

    const t = try std.Thread.spawn(.{}, timeoutWorker, .{&ctx});
    errdefer {
        s.release(io, 1);
        t.join();
    }

    sleepMs(50);
    s.release(io, 1);
    t.join();

    try testing.expect(ctx.acquired.load(.acquire));
    try testing.expect(!ctx.timed_out.load(.acquire));
    try testing.expect(ctx.elapsed_ns >= 40 * ns_per_ms);
    try testing.expect(ctx.elapsed_ns < 1000 * ns_per_ms); // far below the 2000ms timeout
}

test "mt: many concurrent timed acquires all time out near the deadline" {
    const n_threads = 6;
    const timeout_ms = 100;

    var s = Semaphore.init(0);
    var ctxs: [n_threads]TimeoutCtx = undefined;
    var threads: [n_threads]std.Thread = undefined;

    for (&ctxs, &threads) |*c, *t| {
        c.* = TimeoutCtx{ .sem = &s, .n = 1, .timeout_ms = timeout_ms };
        t.* = try std.Thread.spawn(.{}, timeoutWorker, .{c});
    }
    for (threads) |t| t.join();

    for (&ctxs) |*c| {
        try testing.expect(c.timed_out.load(.acquire));
        try testing.expect(!c.acquired.load(.acquire));
        try expectElapsedNear(c.elapsed_ns, timeout_ms);
    }
    try testing.expectEqual(@as(u32, 0), s.currentAvailablePermits());
}

test "mt: insufficient releases wake the waiter but do not change its deadline" {
    const timeout_ms = 200;

    var s = Semaphore.init(0);
    var ctx = TimeoutCtx{ .sem = &s, .n = 5, .timeout_ms = timeout_ms };

    const t = try std.Thread.spawn(.{}, timeoutWorker, .{&ctx});

    // 4 permits in total: every release wakes the waiter, none satisfies it
    var i: usize = 0;
    while (i < 4) : (i += 1) {
        sleepMs(20);
        s.release(io, 1);
    }
    t.join();

    try testing.expect(ctx.timed_out.load(.acquire));
    try expectElapsedNear(ctx.elapsed_ns, timeout_ms);
    try testing.expectEqual(@as(u32, 4), s.currentAvailablePermits());
}

const ProdConsCtx = struct {
    sem: *Semaphore,
    per_thread: usize,
    consumed: std.atomic.Value(u32) = .init(0),
};

fn producerWorker(ctx: *ProdConsCtx) void {
    var i: usize = 0;
    while (i < ctx.per_thread) : (i += 1) ctx.sem.release(io, 1);
}

fn consumerWorker(ctx: *ProdConsCtx) void {
    var i: usize = 0;
    while (i < ctx.per_thread) : (i += 1) {
        ctx.sem.acquire(io, 1) catch return;
        _ = ctx.consumed.fetchAdd(1, .monotonic);
    }
}

test "mt: producers and consumers conserve permits" {
    const n_each = 4;
    const per_thread = 500;

    var s = Semaphore.init(0);
    var ctx = ProdConsCtx{ .sem = &s, .per_thread = per_thread };

    var producers: [n_each]std.Thread = undefined;
    var consumers: [n_each]std.Thread = undefined;
    for (&consumers) |*t| t.* = try std.Thread.spawn(.{}, consumerWorker, .{&ctx});
    for (&producers) |*t| t.* = try std.Thread.spawn(.{}, producerWorker, .{&ctx});
    for (producers) |t| t.join();
    for (consumers) |t| t.join();

    try testing.expectEqual(@as(u32, n_each * per_thread), ctx.consumed.load(.acquire));
    try testing.expectEqual(@as(u32, 0), s.currentAvailablePermits());
}

