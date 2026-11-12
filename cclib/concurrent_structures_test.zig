const root= @import("root.zig");
const std = @import("std");

test "concurrent skiplist_tests" {
    _ = @import("tests/ConcurrentSkipList_test.zig");
    _ = @import("tests/ConcurrentNodeMap_test.zig");
    _= @import("tests/BlockingQueue_test.zig");


}





