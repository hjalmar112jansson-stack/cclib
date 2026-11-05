const std = @import("std");
const map = @import("../concurrent_structures/ConcurrentNodeMap.zig").StaticConcurrentHashMap;



const U64Context = struct {

    pub fn hash(key:u64) u64 {

        return std.hash.Murmur2_64.hashUint64(key);

    }

    pub fn equals(arg1:u64, arg2:u64) bool {

        return arg1 == arg2;

    }


};

const err = error {

   WrongIndexException,

};


test "8_concurrent_threads" {

    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();


    var concurrentMap = try map(u64, u64, U64Context).init(alloc, threaded.io(), 1500000);
    defer concurrentMap.deinit();

    try concurrentMap.startEbr(350);
    defer concurrentMap.stopEbr();

  var threads:[8]std.Thread = undefined;

    for(&threads)|*thread| {


        thread.* = try std.Thread.spawn( .{}, workWrapper, .{&concurrentMap});

    }

    for(0..20)|i| {

        _=i;

        var iterator = try concurrentMap.iterator();

        while(iterator.next())|entry| {

           const result = entry.key + entry.value;

            _=result;
        }

    }

    std.debug.print("all done", .{});

    try concurrentMap.deregister();


    for (threads) |thread| {
       thread.join();
    }

    try std.testing.expectEqual(true, true);




}

test "read_test" {

    const alloc = std.testing.allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();


    var concurrentMap = try map(u64, u64, U64Context).init(alloc, threaded.io(), 150000);
    defer concurrentMap.deinit();


   var i:u64 = 0;

    while(i<100000) : (i+=1){

       _=try concurrentMap.putIfAbsent(i, i);

    }


    var threads: [10]std.Thread = undefined;

    const start = std.Io.Clock.awake.now(threaded.io());
    for (&threads) |*thread| {
        thread.* = try std.Thread.spawn(.{}, readTest, .{&concurrentMap});
    }

    for (threads) |thread| {
        thread.join();
    }

    const elapsed = start.untilNow(threaded.io(), .awake);

   try concurrentMap.deregister();

    std.debug.print("Elapsed: {} ns\n", .{
        elapsed.toNanoseconds(),
    });


}

test "write_test" {

    const alloc = std.heap.smp_allocator;
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();


    var concurrentMap = try map(u64, u64, U64Context).init(alloc, threaded.io(), 10*1000000);
    defer concurrentMap.deinit();


    var i:u64 = 0;


    var threads: [8]std.Thread = undefined;

    const start = std.Io.Clock.awake.now(threaded.io());
    for (&threads) |*thread| {
        thread.* = try std.Thread.spawn(.{}, writeTest, .{&concurrentMap, i});

        i+=1;
    }

    for (threads) |thread| {
        thread.join();
    }

    const elapsed = start.untilNow(threaded.io(), .awake);

    std.debug.print("Elapsed: {} ns\n", .{
        elapsed.toNanoseconds(),
    });






}

fn writeTest(test_map:*map(u64, u64, U64Context), index:u64) !void {

   const offset:u64 = index * 1000000;

    var i:u64 = 0;

    while(i<1000000) : (i+= 1){

        _= try test_map.*.put(i+offset, i+offset);

    }

    try test_map.*.deregister();

}


fn readTest(test_map:*map(u64, u64, U64Context)) void {

    var i: u64 = 0;
    const mod:u64 = 200000;
    while (i < 50000000) : (i += 1) {
        _= test_map.*.get(i % mod);
    }

     test_map.*.deregister() catch return;

}

fn workWrapper(test_map:*map(u64, u64, U64Context)) void {

     doWork(test_map) catch std.debug.print("Worker failed: {}\n", .{ std.Thread.getCurrentId()});

}

  fn doWork(test_map:*map(u64, u64, U64Context)) !void {


     var counter:u32 = 0;

      var prng = std.Random.DefaultPrng.init(12345);
      const rand = prng.random();

      while(counter < 50000){

          const operation = rand.intRangeAtMost(u64, 0, 3);
          const key = rand.intRangeAtMost(u64, 0 ,100000);

          switch (operation) {
              0 => _ =  try test_map.put(key, key),
              1 => _ =  test_map.get(key),
              2 => _ = try test_map.remove(key),
              3 => _ = try test_map.replaceIfPresent(key, key),
              else => return err.WrongIndexException,
          }

          counter+=1;


      }

      test_map.*.deregister() catch return;

}

