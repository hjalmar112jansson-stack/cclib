

test "concurrent_nodemap_tests"{
    _ = @import("tests/ConcurrentNodeMap_test.zig");
}

test "concurrent skiplist_tests" {
    _ = @import("tests/ConcurrentSkipList_test.zig");
}

test "epoch_handler tests" {
    _= @import("tests/EpochHandler_test.zig");
}