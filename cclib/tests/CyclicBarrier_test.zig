const std = @import("std");
const CyclicBarrier = @import("../primitives/CyclicBarrier.zig").CyclicBarrier;
const testing = std.testing;
const Io = std.Io;

const NoCb = CyclicBarrier(null, null);
const Fut = Io.Future(anyerror!void);

const MAX_ROUNDS = 2048;
const MAX_THREADS = 16;

const OrderCtx = struct {
    arrived: [MAX_ROUNDS]u32 = [_]u32{0} ** MAX_ROUNDS,
    violations: u32 = 0,
};

/// Invariants checked after every release of round r:
///   1. all n threads have arrived at round r (nobody is released early)
///   2. not all n threads have arrived at round r+1 (nobody ran a whole round ahead)
fn orderWorker(io: Io, b: *NoCb, ctx: *OrderCtx, rounds: u32, n: u32, id: u32) anyerror!void {
    for (0..rounds) |r| {
        // Stagger some threads so arrival order varies.
        if (id % 3 == 0 and r % 7 == 0) try io.sleep(.fromMilliseconds(1), .awake);

        _ = @atomicRmw(u32, &ctx.arrived[r], .Add, 1, .monotonic);
        try b.arriveAndAwait(io);

        if (@atomicLoad(u32, &ctx.arrived[r], .monotonic) != n) {
            _ = @atomicRmw(u32, &ctx.violations, .Add, 1, .monotonic);
        }
        if (r + 1 < rounds and @atomicLoad(u32, &ctx.arrived[r + 1], .monotonic) >= n) {
            _ = @atomicRmw(u32, &ctx.violations, .Add, 1, .monotonic);
        }
    }
}

fn runOrderTest(b: *NoCb, n: u32, rounds: u32) !void {
    const io = testing.io;
    var ctx: OrderCtx = .{};
    var futs: [MAX_THREADS]Fut = undefined;

    for (0..n) |i| {
        futs[i] = try io.concurrent(orderWorker, .{ io, b, &ctx, rounds, n, @as(u32, @intCast(i)) });
    }
    for (futs[0..n]) |*f| try f.await(io);

    try testing.expectEqual(@as(u32, 0), @atomicLoad(u32, &ctx.violations, .monotonic));
    for (0..rounds) |r| try testing.expectEqual(n, ctx.arrived[r]);
    try testing.expect(!b.isBroken());
}

fn plainWorker(io: Io, b: *NoCb) anyerror!void {
    try b.arriveAndAwait(io);
}

// ---- no barrier action --------------------------------------------------------------------------

test "single participant never blocks, over many cycles" {
    const io = testing.io;
    var b = NoCb.init(1);
    for (0..1000) |_| try b.arriveAndAwait(io);
    try testing.expect(!b.isBroken());
}

test "two threads, one cycle" {
    var b = NoCb.init(2);
    try runOrderTest(&b, 2, 1);
}

test "no thread is released early or runs ahead (varied thread counts)" {
    inline for (.{ 2, 3, 4, 8, 16 }) |n| {
        var b = NoCb.init(n);
        try runOrderTest(&b, n, 100);
    }
}

test "stress: 8 threads, 2000 back-to-back cycles" {
    var b = NoCb.init(8);
    try runOrderTest(&b, 8, 2000);
}

test "generation counter wraps around u32 without breaking anything" {
    var b = NoCb.init(4);
    b.global_cycle_count = std.math.maxInt(u32) - 3; // wraps during the run
    try runOrderTest(&b, 4, 20);
    try testing.expect(b.global_cycle_count < 20); // really wrapped
}

test "barrier is reusable across independent runs" {
    var b = NoCb.init(4);
    try runOrderTest(&b, 4, 10);
    try runOrderTest(&b, 4, 10); // arrivals_count must have been reset to 0
    try testing.expectEqual(@as(u32, 0), b.arrivals_count);
}

test "threads block until the last participant arrives" {
    const io = testing.io;
    var b = NoCb.init(3);

    var f1 = try io.concurrent(plainWorker, .{ io, &b });
    var f2 = try io.concurrent(plainWorker, .{ io, &b });

    // Two of three arrived: nobody may have been released.
    try io.sleep(.fromMilliseconds(100), .awake);
    try testing.expectEqual(@as(u32, 2), @atomicLoad(u32, &b.arrivals_count, .acquire));
    try testing.expectEqual(@as(u32, 0), @atomicLoad(u32, &b.global_cycle_count, .acquire));

    // Last arrival (this thread) releases everyone.
    try b.arriveAndAwait(io);
    try f1.await(io);
    try f2.await(io);
    try testing.expectEqual(@as(u32, 1), @atomicLoad(u32, &b.global_cycle_count, .acquire));
    try testing.expectEqual(@as(u32, 0), @atomicLoad(u32, &b.arrivals_count, .acquire));
}

// ---- cancellation / broken state ----------------------------------------------------------------

test "cancelling a waiter breaks the barrier and releases the others with an error" {
    const io = testing.io;
    var b = NoCb.init(4);

    // Only 3 of 4 participants show up, so everyone parks in futexWait.
    var futs: [3]Fut = undefined;
    for (&futs) |*f| f.* = try io.concurrent(plainWorker, .{ io, &b });

    try io.sleep(.fromMilliseconds(100), .awake);
    try testing.expect(!b.isBroken());

    // Interrupt one thread.
    try testing.expectError(error.Canceled, futs[0].cancel(io));
    try testing.expect(b.isBroken());

    // The remaining waiters must not hang: they are woken with BrokenBarrier.
    for (futs[1..]) |*f| try testing.expectError(error.BrokenBarrier, f.await(io));
}

test "arriving at a broken barrier fails immediately and does not count as an arrival" {
    const io = testing.io;
    var b = NoCb.init(2);

    var f = try io.concurrent(plainWorker, .{ io, &b });
    try io.sleep(.fromMilliseconds(100), .awake);
    try testing.expectError(error.Canceled, f.cancel(io));
    try testing.expect(b.isBroken());

    const arrivals_before = @atomicLoad(u32, &b.arrivals_count, .acquire);
    try testing.expectError(error.BrokenBarrier, b.arriveAndAwait(io));
    try testing.expectError(error.BrokenBarrier, b.arriveAndAwait(io));
    try testing.expectEqual(arrivals_before, @atomicLoad(u32, &b.arrivals_count, .acquire));
}

test "barrier broken after several healthy cycles" {
    const io = testing.io;
    var b = NoCb.init(3);
    try runOrderTest(&b, 3, 25);
    try testing.expect(!b.isBroken());

    var futs: [2]Fut = undefined;
    for (&futs) |*f| f.* = try io.concurrent(plainWorker, .{ io, &b });
    try io.sleep(.fromMilliseconds(100), .awake);

    try testing.expectError(error.Canceled, futs[1].cancel(io));
    try testing.expect(b.isBroken());
    try testing.expectError(error.BrokenBarrier, futs[0].await(io));
}

test "cancelling the same barrier twice is harmless" {
    const io = testing.io;
    var b = NoCb.init(4);

    var futs: [3]Fut = undefined;
    for (&futs) |*f| f.* = try io.concurrent(plainWorker, .{ io, &b });
    try io.sleep(.fromMilliseconds(100), .awake);

    // Cancel two waiters back to back; the second may find the barrier already broken
    // (and so return BrokenBarrier or Canceled depending on timing) but must never hang.
    const r0 = futs[0].cancel(io);
    const r1 = futs[1].cancel(io);
    try testing.expect(b.isBroken());
    if (r0) |_| return error.TestUnexpectedResult else |e| try testing.expect(e == error.Canceled or e == error.BrokenBarrier);
    if (r1) |_| return error.TestUnexpectedResult else |e| try testing.expect(e == error.Canceled or e == error.BrokenBarrier);
    try testing.expectError(error.BrokenBarrier, futs[2].await(io));
}

// ---- barrier action (function + args) -----------------------------------------------------------

const CbState = struct {
    n: u32 = 0,
    calls: u32 = 0, // incremented by the action, read by workers after release
    plain: u32 = 0, // deliberately NON-atomic: tests that the action's writes are published
    arrived_total: u32 = 0, // incremented by workers before arriving
    in_action: u32 = 0,
    violations: u32 = 0,
};

var cb_state: CbState = .{};

fn onCycle(state: *CbState) void {
    // Overlapping actions would be a bug.
    if (@atomicRmw(u32, &state.in_action, .Xchg, 1, .acq_rel) != 0) {
        _ = @atomicRmw(u32, &state.violations, .Add, 1, .monotonic);
    }

    state.plain += 1; // non-atomic on purpose
    const calls = @atomicRmw(u32, &state.calls, .Add, 1, .monotonic) + 1;

    // Everyone must have arrived for this cycle, and nobody for the next: exactly calls * n so far.
    if (@atomicLoad(u32, &state.arrived_total, .acquire) != calls * state.n) {
        _ = @atomicRmw(u32, &state.violations, .Add, 1, .monotonic);
    }

    @atomicStore(u32, &state.in_action, 0, .release);
}

const CbBarrier = CyclicBarrier(onCycle, .{&cb_state});

fn cbWorker(io: Io, b: *CbBarrier, rounds: u32) anyerror!void {
    for (0..rounds) |r| {
        _ = @atomicRmw(u32, &cb_state.arrived_total, .Add, 1, .release);
        try b.arriveAndAwait(io);

        // The action ran *before* release, so its (non-atomic) write must be visible, and no further
        // action may have run yet (nobody can start the next cycle without us).
        if (cb_state.plain != r + 1) {
            _ = @atomicRmw(u32, &cb_state.violations, .Add, 1, .monotonic);
        }
    }
}

test "barrier action runs exactly once per cycle, before release, never overlapping" {
    const io = testing.io;
    const n: u32 = 8;
    const rounds: u32 = 300;

    cb_state = .{ .n = n };
    var b = CbBarrier.init(n);

    var futs: [n]Fut = undefined;
    for (&futs) |*f| f.* = try io.concurrent(cbWorker, .{ io, &b, rounds });
    for (&futs) |*f| try f.await(io);

    try testing.expectEqual(rounds, cb_state.calls);
    try testing.expectEqual(rounds, cb_state.plain);
    try testing.expectEqual(n * rounds, cb_state.arrived_total);
    try testing.expectEqual(@as(u32, 0), cb_state.violations);
    try testing.expect(!b.isBroken());
}

test "barrier action does not run when the cycle never completes" {
    const io = testing.io;

    cb_state = .{ .n = 3 };
    var b = CbBarrier.init(3);

    var futs: [2]Fut = undefined;
    for (&futs) |*f| f.* = try io.concurrent(cbWorker, .{ io, &b, @as(u32, 1) });
    try io.sleep(.fromMilliseconds(100), .awake);

    try testing.expectEqual(@as(u32, 0), @atomicLoad(u32, &cb_state.calls, .acquire));

    try testing.expectError(error.Canceled, futs[0].cancel(io));
    try testing.expectError(error.BrokenBarrier, futs[1].await(io));
    try testing.expectEqual(@as(u32, 0), @atomicLoad(u32, &cb_state.calls, .acquire)); // still never ran
}

// A printing action, so there is visible output (run `zig test ... ` and look at stderr).
const PrintState = struct { cycles: u32 = 0 };
var print_state: PrintState = .{};

fn printAction(state: *PrintState, tag: u32) void {
    state.cycles += 1;
    std.debug.print("[barrier action] tag={d} cycle={d} done\n", .{ tag, state.cycles });
}

const PrintBarrier = CyclicBarrier(printAction, .{ &print_state, @as(u32, 7) });

fn printWorker(io: Io, b: *PrintBarrier, rounds: u32) anyerror!void {
    for (0..rounds) |_| try b.arriveAndAwait(io);
}

test "barrier action with multiple args prints once per cycle" {
    const io = testing.io;
    print_state = .{};
    var b = PrintBarrier.init(3);

    var futs: [3]Fut = undefined;
    for (&futs) |*f| f.* = try io.concurrent(printWorker, .{ io, &b, @as(u32, 3) });
    for (&futs) |*f| try f.await(io);

    try testing.expectEqual(@as(u32, 3), print_state.cycles);
}