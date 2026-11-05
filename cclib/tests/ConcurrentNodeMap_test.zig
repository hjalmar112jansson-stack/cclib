const std = @import("std");
const ebr = @import("../concurrent_structures/EpochHandle.zig").EpochHandle;
const map = @import("../concurrent_structures/ConcurrentNodeMap.zig").StaticConcurrentHashMap;
const Atomic = std.atomic.Value;


const U64Context = struct {

    pub fn hash(key:u64) u64 {

        return std.hash.Murmur2_64.hashUint64(key);

    }

    pub fn equals(arg1:u64, arg2:u64) bool {

        return arg1 == arg2;

    }

    pub fn equalsWithNull(arg1:?u64, arg2:?u64) bool {

        if (arg1) |nbr1| {
            if (arg2) |nbr2| {
                return nbr1 == nbr2;
            }
        }

        return false;

    }

    pub fn returnNull(key:u64, value:?u64) ?u64 {

        _=key;
        _=value;

        return null;

    }

    pub fn incrementByOneOrSetOneIfNull(key:u64, value:?u64) ?u64 {

        _=key;

        if(value)|v| {

            return v+1;


        }else {
            return 1;
        }

    }

    pub fn returnKeyPlusValue(key: u64, value: ?u64) ?u64 {
        if (value) |v| {
            return key + v;
        }

        return key;
    }

    pub fn incrementByOneIfEven(key:u64, value:?u64)?u64 {

        _=key;

        if(value)|v| {

            if(v%2 == 0){

                return v + 1;

            }

        }

        return value;

    }

    pub fn returnSame(key:u64, value:?u64)?u64 {

        _=key;

        return value;

    }


};

const Node = struct {

    next_node:?*Node,

};

const Bucket= struct {
    bucket_lock: std.Io.Mutex  = .init,
    first_node: Atomic(?*Node) align(64) = Atomic(?*Node).init(null),
} ;


test "putIfAbsent inserts and refuses duplicate" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var concurrentMap = try map(u64, u64, U64Context).init(alloc, threaded.io(), 100);
    defer concurrentMap.deinit();


    const first_insert = try concurrentMap.putIfAbsent(42, 100);
    const second_insert = try concurrentMap.putIfAbsent(42, 200);

    const value = concurrentMap.get(42);

    try concurrentMap.deregister();

    try std.testing.expect(first_insert);
    try std.testing.expect(!second_insert);
    try std.testing.expectEqual(@as(?u64, 100), value);
}

test "get returns null for missing key and value for existing key" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var concurrentMap = try map(u64, u64, U64Context).init(alloc, threaded.io(), 100);
    defer concurrentMap.deinit();

    const missing_before = concurrentMap.get(123);

    _ = try concurrentMap.putIfAbsent(123, 999);

    const existing = concurrentMap.get(123);
    const missing_after = concurrentMap.get(456);

    try concurrentMap.deregister();

    try std.testing.expectEqual(@as(?u64, null), missing_before);
    try std.testing.expectEqual(@as(?u64, 999), existing);
    try std.testing.expectEqual(@as(?u64, null), missing_after);
}

test "replace only replaces an existing key" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var concurrentMap = try map(u64, u64, U64Context).init(alloc, threaded.io(), 100);
    defer concurrentMap.deinit();

    const missing_replace = try concurrentMap.replaceIfPresent(50, 500);

    _ = try concurrentMap.putIfAbsent(50, 100);

    const first_replace = try concurrentMap.replaceIfPresent(50, 200);
    const second_replace = try concurrentMap.replaceIfPresent(50, 300);

    const value = concurrentMap.get(50);

    try concurrentMap.deregister();

    try std.testing.expect(!missing_replace);
    try std.testing.expect(first_replace);
    try std.testing.expect(second_replace);
    try std.testing.expectEqual(@as(?u64, 300), value);
}

test "remove deletes existing key and refuses missing key" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var concurrentMap = try map(u64, u64, U64Context).init(alloc, threaded.io(), 100);
    defer concurrentMap.deinit();

    _ = try concurrentMap.putIfAbsent(77, 1234);

    const first_remove = try concurrentMap.remove(77);
    const second_remove = try concurrentMap.remove(77);

    const value = concurrentMap.get(77);

    try concurrentMap.deregister();

    try std.testing.expect(first_remove);
    try std.testing.expect(!second_remove);
    try std.testing.expectEqual(@as(?u64, null), value);
}

test "full key lifecycle: insert replace remove reinsert" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var concurrentMap = try map(u64, u64, U64Context).init(alloc, threaded.io(), 100);
    defer concurrentMap.deinit();

    try std.testing.expect(try concurrentMap.putIfAbsent(1000, 1));

    try std.testing.expectEqual(
        @as(?u64, 1),
        concurrentMap.get(1000),
    );

    try std.testing.expect(try concurrentMap.replaceIfPresent(1000, 2));

    try std.testing.expectEqual(
        @as(?u64, 2),
        concurrentMap.get(1000),
    );

    try std.testing.expect(try concurrentMap.replaceIfPresent(1000, 3));

    try std.testing.expectEqual(
        @as(?u64, 3),
        concurrentMap.get(1000),
    );

    try std.testing.expect(try concurrentMap.remove(1000));

    try std.testing.expectEqual(
        @as(?u64, null),
        concurrentMap.get(1000),
    );

    try std.testing.expect(try concurrentMap.putIfAbsent(1000, 4));

    const final_value = concurrentMap.get(1000);

    try concurrentMap.deregister();

    try std.testing.expectEqual(@as(?u64, 4), final_value);
}

test "zero is a valid value" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var concurrentMap = try map(u64, u64, U64Context).init(alloc, threaded.io(), 100);
    defer concurrentMap.deinit();

    const inserted = try concurrentMap.putIfAbsent(1, 0);
    const duplicate = try concurrentMap.putIfAbsent(1, 123);

    const replaced = try concurrentMap.replaceIfPresent(1, 999);
    const value_after_replace = concurrentMap.get(1);

    try concurrentMap.deregister();

    try std.testing.expect(inserted);
    try std.testing.expect(!duplicate);
    try std.testing.expect(replaced);
    try std.testing.expectEqual(@as(?u64, 999), value_after_replace);
}

test "multiple keys in the same bucket remain independent" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var concurrentMap = try map(u64, u64, U64Context).init(alloc, threaded.io(), 1);
    defer concurrentMap.deinit();

    const key_a: u64 = 1;
    const key_b: u64 = 150001;
    const key_c: u64 = 300001;
    const key_d: u64 = 450001;

    try std.testing.expect(
        try concurrentMap.putIfAbsent(key_a, 10),
    );

    try std.testing.expect(
        try concurrentMap.putIfAbsent(key_b, 20),
    );

    try std.testing.expect(
        try concurrentMap.putIfAbsent(key_c, 30),
    );

    try std.testing.expect(
        try concurrentMap.putIfAbsent(key_d, 40),
    );

    try std.testing.expectEqual(@as(?u64, 10), concurrentMap.get(key_a));
    try std.testing.expectEqual(@as(?u64, 20), concurrentMap.get(key_b));
    try std.testing.expectEqual(@as(?u64, 30), concurrentMap.get(key_c));
    try std.testing.expectEqual(@as(?u64, 40), concurrentMap.get(key_d));

    try std.testing.expect(try concurrentMap.replaceIfPresent(key_b, 200));
    try std.testing.expect(try concurrentMap.remove(key_c));

    const value_a = concurrentMap.get(key_a);
    const value_b = concurrentMap.get(key_b);
    const value_c = concurrentMap.get(key_c);
    const value_d = concurrentMap.get(key_d);

    try concurrentMap.deregister();

    try std.testing.expectEqual(@as(?u64, 10), value_a);
    try std.testing.expectEqual(@as(?u64, 200), value_b);
    try std.testing.expectEqual(@as(?u64, null), value_c);
    try std.testing.expectEqual(@as(?u64, 40), value_d);
}

test "replace and remove at bucket head" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var concurrentMap = try map(u64, u64, U64Context).init(alloc, threaded.io(), 1);
    defer concurrentMap.deinit();

    const key_a: u64 = 7;
    const key_b: u64 = 150007;
    const key_c: u64 = 300007;

    try std.testing.expect(
        try concurrentMap.putIfAbsent(key_a, 100),
    );

    try std.testing.expect(
        try concurrentMap.putIfAbsent(key_b, 200),
    );

    try std.testing.expect(
        try concurrentMap.putIfAbsent(key_c, 300),
    );

    // key_c is currently the head.
    try std.testing.expect(
        try concurrentMap.replaceIfPresent(key_c, 999),
    );

    try std.testing.expectEqual(
        @as(?u64, 999),
        concurrentMap.get(key_c),
    );

    // Remove the current head.
    try std.testing.expect(
        try concurrentMap.remove(key_c),
    );

    const head_removed_value = concurrentMap.get(key_c);
    const a_value = concurrentMap.get(key_a);
    const b_value = concurrentMap.get(key_b);

    try concurrentMap.deregister();

    try std.testing.expectEqual(@as(?u64, null), head_removed_value);
    try std.testing.expectEqual(@as(?u64, 100), a_value);
    try std.testing.expectEqual(@as(?u64, 200), b_value);
}

test "mixed operations preserve map state" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var concurrentMap = try map(u64, u64, U64Context).init(alloc, threaded.io(), 100);
    defer concurrentMap.deinit();

    // Initial population.
    try std.testing.expect(
        try concurrentMap.putIfAbsent(10, 10),
    );

    try std.testing.expect(
        try concurrentMap.putIfAbsent(20, 20),
    );

    try std.testing.expect(
        try concurrentMap.putIfAbsent(30, 30),
    );

    // Failed duplicate insertion.
    try std.testing.expect(
        !(try concurrentMap.putIfAbsent(20, 999)),
    );

    // Replace middle node.
    try std.testing.expect(
        try concurrentMap.replaceIfPresent(20, 200),
    );

    // Remove head.
    try std.testing.expect(
        try concurrentMap.remove(30),
    );

    // Replace remaining head.
    try std.testing.expect(
        try concurrentMap.replaceIfPresent(20, 201),
    );

    // Remove another node.
    try std.testing.expect(
        try concurrentMap.remove(10),
    );

    // Missing operations.
    try std.testing.expect(
        !(try concurrentMap.replaceIfPresent(999, 999)),
    );

    try std.testing.expect(
        !(try concurrentMap.remove(999)),
    );

    // Reinsert removed key.
    try std.testing.expect(
        try concurrentMap.putIfAbsent(10, 1000),
    );

    // Check everything before deregistering.
    const value_10 = concurrentMap.get(10);
    const value_20 = concurrentMap.get(20);
    const value_30 = concurrentMap.get(30);
    const value_999 = concurrentMap.get(999);

    try concurrentMap.deregister();

    try std.testing.expectEqual(@as(?u64, 1000), value_10);
    try std.testing.expectEqual(@as(?u64, 201), value_20);
    try std.testing.expectEqual(@as(?u64, null), value_30);
    try std.testing.expectEqual(@as(?u64, null), value_999);
}

test "compute: absent -> null" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var concurrentMap = try map(u64, u64, U64Context).init(
        alloc,
        threaded.io(),
        100,
    );
    defer concurrentMap.deinit();

    const modified = try concurrentMap.compute(
        1,
        U64Context.returnNull,
        U64Context.equalsWithNull,
    );

    try std.testing.expect(!modified);
    try std.testing.expect(concurrentMap.get(1) == null);

    try concurrentMap.deregister();
}

test "compute: absent -> value" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var concurrentMap = try map(u64, u64, U64Context).init(
        alloc,
        threaded.io(),
        100,
    );
    defer concurrentMap.deinit();

    const modified = try concurrentMap.compute(
        1,
        U64Context.incrementByOneOrSetOneIfNull,
        U64Context.equalsWithNull,
    );

    try std.testing.expect(modified);
    try std.testing.expectEqual(
        @as(?u64, 1),
        concurrentMap.get(1),
    );

    try concurrentMap.deregister();
}

test "compute: present -> same value" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var concurrentMap = try map(u64, u64, U64Context).init(
        alloc,
        threaded.io(),
        100,
    );
    defer concurrentMap.deinit();

    _ = try concurrentMap.put(1, 42);

    const modified = try concurrentMap.compute(
        1,
        U64Context.returnSame,
        U64Context.equalsWithNull,
    );

    try std.testing.expect(!modified);
    try std.testing.expectEqual(
        @as(?u64, 42),
        concurrentMap.get(1),
    );

    try concurrentMap.deregister();
}

test "compute: present -> different value" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var concurrentMap = try map(u64, u64, U64Context).init(
        alloc,
        threaded.io(),
        100,
    );
    defer concurrentMap.deinit();

    _ = try concurrentMap.put(1, 42);

    const modified = try concurrentMap.compute(
        1,
        U64Context.incrementByOneOrSetOneIfNull,
        U64Context.equalsWithNull,
    );

    try std.testing.expect(modified);
    try std.testing.expectEqual(
        @as(?u64, 43),
        concurrentMap.get(1),
    );

    try concurrentMap.deregister();
}

test "compute: present -> null" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var concurrentMap = try map(u64, u64, U64Context).init(
        alloc,
        threaded.io(),
        100,
    );
    defer concurrentMap.deinit();

    _ = try concurrentMap.put(1, 42);

    const modified = try concurrentMap.compute(
        1,
        U64Context.returnNull,
        U64Context.equalsWithNull,
    );

    try std.testing.expect(modified);
    try std.testing.expect(concurrentMap.get(1) == null);

    try concurrentMap.deregister();
}

test "compute: callback receives key and old value" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var concurrentMap = try map(u64, u64, U64Context).init(
        alloc,
        threaded.io(),
        100,
    );
    defer concurrentMap.deinit();

    _ = try concurrentMap.put(10, 20);

    const modified = try concurrentMap.compute(
        10,
        U64Context.returnKeyPlusValue,
        U64Context.equalsWithNull,
    );

    try std.testing.expect(modified);
    try std.testing.expectEqual(
        @as(?u64, 30),
        concurrentMap.get(10),
    );

    try concurrentMap.deregister();
}


test "compute: conditional modification" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var concurrentMap = try map(u64, u64, U64Context).init(
        alloc,
        threaded.io(),
        100,
    );
    defer concurrentMap.deinit();

    _ = try concurrentMap.put(1, 2);

    // 2 is even, so the callback should return 3.
    var modified = try concurrentMap.compute(
        1,
        U64Context.incrementByOneIfEven,
        U64Context.equalsWithNull,
    );

    try std.testing.expect(modified);
    try std.testing.expectEqual(
        @as(?u64, 3),
        concurrentMap.get(1),
    );

    // 3 is odd, so the callback should return 3 unchanged.
    modified = try concurrentMap.compute(
        1,
        U64Context.incrementByOneIfEven,
        U64Context.equalsWithNull,
    );

    try std.testing.expect(!modified);
    try std.testing.expectEqual(
        @as(?u64, 3),
        concurrentMap.get(1),
    );

    try concurrentMap.deregister();
}

test "computeIfAbsent: key already present" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var concurrentMap = try map(u64, u64, U64Context).init(
        alloc,
        threaded.io(),
        100,
    );
    defer concurrentMap.deinit();

    _ = try concurrentMap.put(1, 42);

    const modified = try concurrentMap.computeIfAbsent(
        1,
        U64Context.incrementByOneIfEven,
        U64Context.equalsWithNull,
    );

    try std.testing.expect(!modified);
    try std.testing.expectEqual(
        @as(?u64, 42),
        concurrentMap.get(1),
    );

    try concurrentMap.deregister();
}

test "computeIfAbsent: absent -> value" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();



    var concurrentMap = try map(u64, u64, U64Context).init(
        alloc,
        threaded.io(),
        100,
    );
    defer concurrentMap.deinit();

    const modified = try concurrentMap.computeIfAbsent(
        1,
        U64Context.incrementByOneOrSetOneIfNull,
        U64Context.equalsWithNull,
    );

    try std.testing.expect(modified);
    try std.testing.expectEqual(
        @as(?u64, 1),
        concurrentMap.get(1),
    );

    try concurrentMap.deregister();
}


test "computeIfAbsent: absent -> null" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var concurrentMap = try map(u64, u64, U64Context).init(
        alloc,
        threaded.io(),
        100,
    );
    defer concurrentMap.deinit();

    const modified = try concurrentMap.computeIfAbsent(
        1,
        U64Context.returnNull,
        U64Context.equalsWithNull,
    );

    try std.testing.expect(!modified);
    try std.testing.expect(concurrentMap.get(1) == null);

    try concurrentMap.deregister();
}

test "computeIfPresent: present -> null" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var concurrentMap = try map(u64, u64, U64Context).init(
        alloc,
        threaded.io(),
        100,
    );
    defer concurrentMap.deinit();

    _ = try concurrentMap.put(1, 42);

    const modified = try concurrentMap.computeIfPresent(
        1,
        U64Context.returnNull,
        U64Context.equalsWithNull,
    );

    try std.testing.expect(modified);
    try std.testing.expect(concurrentMap.get(1) == null);

    try concurrentMap.deregister();
}

test "computeIfPresent: present -> different value" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var concurrentMap = try map(u64, u64, U64Context).init(
        alloc,
        threaded.io(),
        100,
    );
    defer concurrentMap.deinit();

    _ = try concurrentMap.put(1, 42);

    const modified = try concurrentMap.computeIfPresent(
        1,
        U64Context.incrementByOneOrSetOneIfNull,
        U64Context.equalsWithNull,
    );

    try std.testing.expect(modified);
    try std.testing.expectEqual(
        @as(?u64, 43),
        concurrentMap.get(1),
    );

    try concurrentMap.deregister();
}

test "computeIfPresent: present -> same value" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var concurrentMap = try map(u64, u64, U64Context).init(
        alloc,
        threaded.io(),
        100,
    );
    defer concurrentMap.deinit();

    _ = try concurrentMap.put(1, 43);

    const modified = try concurrentMap.computeIfPresent(
        1,
        U64Context.incrementByOneIfEven,
        U64Context.equalsWithNull,
    );

    try std.testing.expect(!modified);
    try std.testing.expectEqual(
        @as(?u64, 43),
        concurrentMap.get(1),
    );

    try concurrentMap.deregister();
}

test "computeIfPresent: absent" {
    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var concurrentMap = try map(u64, u64, U64Context).init(
        alloc,
        threaded.io(),
        100,
    );
    defer concurrentMap.deinit();

    const modified = try concurrentMap.computeIfPresent(
        1,
        U64Context.incrementByOneOrSetOneIfNull,
        U64Context.equalsWithNull,
    );

    try std.testing.expect(!modified);
    try std.testing.expect(concurrentMap.get(1) == null);

    try concurrentMap.deregister();
}

test "Iterator - empty map" {
    const alloc = std.testing.allocator;

    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var concurrentMap = try map(u64, u64, U64Context).init(
        alloc,
        threaded.io(),
        100,
    );
    defer concurrentMap.deinit();

    var iterator = try concurrentMap.iterator();

    try std.testing.expect(iterator.next() == null);

   try concurrentMap.deregister();
}

test "Iterator - single element" {
    const alloc = std.testing.allocator;

    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var concurrentMap = try map(u64, u64, U64Context).init(
        alloc,
        threaded.io(),
        100,
    );
    defer concurrentMap.deinit();

    try concurrentMap.put(42, 100);

    var iterator = try concurrentMap.iterator();

    const entry = iterator.next();

    try concurrentMap.deregister();
    try std.testing.expect(entry != null);
    try std.testing.expectEqual(@as(u64, 42), entry.?.key);
    try std.testing.expectEqual(@as(u64, 100), entry.?.value);

    // Nothing else should be returned.
    try std.testing.expect(iterator.next() == null);

    // And once exhausted, it should remain exhausted.
    try std.testing.expect(iterator.next() == null);
}

test "Iterator - retrieves all elements" {
    const alloc = std.testing.allocator;

    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var concurrentMap = try map(u64, u64, U64Context).init(
        alloc,
        threaded.io(),
        100,
    );
    defer concurrentMap.deinit();

    const number_of_entries:u64 = 50;

    for (0..number_of_entries) |i| {
        const key:u64 = @intCast(i);
        try concurrentMap.put(key, key * 10);
    }

    var iterator = try concurrentMap.iterator();

    var seen = [_]bool{false} ** number_of_entries;
    var count:u64 = 0;

    while (iterator.next()) |entry| {

        try std.testing.expect(entry.key < number_of_entries);

        // Every key should appear exactly once.
        try std.testing.expect(!seen[entry.key]);

        seen[entry.key] = true;

        try std.testing.expectEqual(
            entry.key * 10,
            entry.value,
        );

        count += 1;
    }

    try std.testing.expectEqual(number_of_entries, count);

    for (seen) |was_seen| {
        try std.testing.expect(was_seen);
    }

   try concurrentMap.deregister();
}

test "Iterator - traverses linked nodes within buckets" {
    const alloc = std.testing.allocator;

    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var concurrentMap = try map(u64, u64, U64Context).init(
        alloc,
        threaded.io(),
        2,
    );
    defer concurrentMap.deinit();

    const number_of_entries:u64 = 4;

    for (0..number_of_entries) |i| {
        const key:u64 = @intCast(i);
        try concurrentMap.put(key, key * 100);
    }

    var iterator = try concurrentMap.iterator();

    var seen = [_]bool{false} ** number_of_entries;
    var count:u64 = 0;

    while (iterator.next()) |entry| {

        try std.testing.expect(entry.key < number_of_entries);

        try std.testing.expect(!seen[entry.key]);

        seen[entry.key] = true;

        try std.testing.expectEqual(
            entry.key * 100,
            entry.value,
        );

        count += 1;
    }

    try concurrentMap.deregister();

    try std.testing.expectEqual(number_of_entries, count);

    for (seen) |was_seen| {
        try std.testing.expect(was_seen);
    }
}

test "Iterator - skips empty buckets" {
    const alloc = std.testing.allocator;

    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();

    var concurrentMap = try map(u64, u64, U64Context).init(
        alloc,
        threaded.io(),
        100,
    );
    defer concurrentMap.deinit();

    try concurrentMap.put(1, 10);
    try concurrentMap.put(50, 500);
    try concurrentMap.put(99, 990);

    var iterator = try concurrentMap.iterator();

    var seen:[3]bool = .{ false, false, false };
    var count:u64 = 0;

    while (iterator.next()) |entry| {

        switch (entry.key) {
            1 => {
                try std.testing.expect(!seen[0]);
                seen[0] = true;
            },
            50 => {
                try std.testing.expect(!seen[1]);
                seen[1] = true;
            },
            99 => {
                try std.testing.expect(!seen[2]);
                seen[2] = true;
            },
            else => {
                try std.testing.expect(false);
            },
        }

        count += 1;
    }

    try concurrentMap.deregister();
    try std.testing.expectEqual(@as(u64, 3), count);

    for (seen) |was_seen| {
        try std.testing.expect(was_seen);
    }
}

test "Bucket layout" {
    try std.testing.expectEqual(@as(usize, 64), @alignOf(Bucket));
    try std.testing.expectEqual(@as(usize, 64), @sizeOf(Bucket));
}
