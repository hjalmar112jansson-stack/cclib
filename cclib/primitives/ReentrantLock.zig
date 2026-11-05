const std = @import("std");

const NO_OWNER: std.Thread.Id = 0;

pub const ReentrantLock = struct {

    const Self = @This();

    mutex_lock: std.Io.Mutex = .init,
    hold_count: usize = 0,
    owner:std.atomic.Value(std.Thread.Id) = std.atomic.Value(std.Thread.Id).init(NO_OWNER),

   pub const init = Self{};

    const err = error {

    IllegalMonitorStateException,

    };

    pub fn lock(self:*Self, io: std.Io) !void{

        const current_thread_id = std.Thread.getCurrentId();

        if(self.owner.load(.acquire) == current_thread_id){

            self.hold_count+=1;
            return;

        }

        try self.mutex_lock.lock(io);
        self.hold_count = 1;
        self.owner.store(current_thread_id, .release);





    }

    pub fn lockNoInterrupt(self:*Self, io:std.Io) void {
        const current_thread_id = std.Thread.getCurrentId();

        if(self.owner.load(.acquire) == current_thread_id){

            self.hold_count+=1;
            return;

        }

        self.mutex_lock.lockUncancelable(io);
        self.hold_count = 1;
        self.owner.store(current_thread_id, .release);





    }

    pub fn tryLock(self:*Self) bool {

        const current_thread_id = std.Thread.getCurrentId();

        if(self.owner.load(.acquire) == current_thread_id){

            self.hold_count+=1;

            return true;

        }

         if(self.mutex_lock.tryLock()){

             self.hold_count = 1;
             self.owner.store(current_thread_id, .release);

             return true;

         }

        return false;


    }

    pub fn unlock(self:*Self, io:std.Io) !void {

        const current_thread_id = std.Thread.getCurrentId();

        if(self.owner.load(.acquire) != current_thread_id){
            return err.IllegalMonitorStateException;
        }

        self.hold_count-=1;

        if(self.hold_count == 0){

            self.owner.store(NO_OWNER, .release);

            self.mutex_lock.unlock(io);


        }

    }

    pub fn unlockAssumeOwnership(self:*Self, io:std.Io) void {

        self.hold_count-=1;

        if(self.hold_count == 0){

            self.owner.store(NO_OWNER, .release);

            self.mutex_lock.unlock(io);


        }


    }

};