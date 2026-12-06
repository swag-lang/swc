#global private

var dropPanics: u32

func recordDropPanic(_: maybe string, _: Swag.SourceCodeLocation)
{
    dropPanics += 1
}

// Keep storage alive after an explicit destructor call so the old assert-only destructor can
// fail this test without leaving a queued node in an abandoned test frame.
#test
{
    var joined = false
    dropPanics = 0
    let ready = withBlockedWorkers(func|ref joined|()
    {
        var completed: Swag.AtomicFlag
        var task:      Swag.Task
        task.submit(func|ref completed|() { discard completed.raise() })

        let context       = Swag.getContext()
        let previousPanic = context.panic
        context.panic = ref recordDropPanic
        task.opDrop()
        context.panic = previousPanic
        joined        = completed.isRaised() and task.isDone()
        task.wait()
    })
    Swag.require(ready)
    Swag.require(Swag.jit() or (joined and dropPanics == 0))
}

struct ParentFailure
{
    value: u64
}

func joinWhileFailing(succeeded, failed: *Swag.AtomicValue!{u32}) fail
{
    var task: Swag.Task
    task.submit(func|succeeded, failed|()
    {
        defer #nofail succeeded.add(1)
        defer #fail failed.add(1)
    })
    defer task.wait()
    fail ParentFailure{42}
}

func leaveTaskScope(completed, succeeded, failed, parentFailed: *Swag.AtomicValue!{u32}, path: u32) fail
{
    defer #fail parentFailed.add(1)
    var task: Swag.Task
    task.submit(func|completed, succeeded, failed|()
    {
        defer #nofail succeeded.add(1)
        defer #fail failed.add(1)
        completed.add(1)
    })
    if path == 1
    {
        return
    }
    if path == 2
    {
        fail ParentFailure{42}
    }
}

func raiseParentFailure(value: u64) fail
{
    fail ParentFailure{value}
}

func completeDescendants(depth: u32, completed: *Swag.AtomicValue!{u32})
{
    if depth == 0
    {
        completed.add(1)
        return
    }
    var child: Swag.Task
    child.submit(func|depth, completed|() { completeDescendants(depth - 1, completed) })
}

// Joining a group allows inline and overflow children to be reused with fresh captures.
#test
{
    var total: Swag.AtomicValue!{u32}
    var group: Swag.TaskGroup
    for round in 3_u32
    {
        let value = round + 1
        for 5
        {
            group.spawn(func|ref total, value|() { total.add(value) })
        }
        expect group.join()
        Swag.require(not group.isCancelled())
        Swag.require(total.load() == 5 * value * (value + 1) / 2)
    }
}

// Recycled groups stop observing the cancellation scope that submitted their last child.
#test
{
    var group: Swag.TaskGroup
    var task:  Swag.Task
    let owner = ref task
    task.submit(func|ref group, owner|()
    {
        owner.cancel()
        group.spawn(func() {})
        Swag.assert(group.isCancelled())
        expect group.join()
        Swag.assert(not group.isCancelled())
    })
    expect task.take()
}

// Successful nesting uses task frames, not error stack levels.
#test
{
    var completed: Swag.AtomicValue!{u32}
    completeDescendants(40, ref completed)
    Swag.require(completed.load() == 1)
}

func dropGroupWhileFailing(succeeded, failed: *Swag.AtomicValue!{u32}) fail
{
    var group: Swag.TaskGroup
    group.spawn(func|succeeded, failed|()
    {
        defer #nofail succeeded.add(1)
        defer #fail failed.add(1)
        catch raiseParentFailure(7)
        {
            succeeded.add(10)
        }
    })
    fail ParentFailure{42}
}

// A child's handled failure must neither overwrite the parent's error nor change its outcome.
#test
{
    var valid = false
    let ready = withBlockedWorkers(func|ref valid|()
    {
        var succeeded:    Swag.AtomicValue!{u32}
        var failed:       Swag.AtomicValue!{u32}
        var errorOutcome: Swag.Error
        catch dropGroupWhileFailing(ref succeeded, ref failed) into errorOutcome
        let error = errorOutcome.value()
        valid = error != null and (error is ParentFailure)
        if valid
        {
            valid = assume cast(*const ParentFailure, error).value == 42
        }
        valid = valid and succeeded.load() == 11 and failed.load() == 0
    })
    Swag.require(ready)
    Swag.require(Swag.jit() or valid)
}

// Implicit destruction joins on normal exit, early return and failure, before outer cleanup.
#test
{
    var completed:    Swag.AtomicValue!{u32}
    var succeeded:    Swag.AtomicValue!{u32}
    var failed:       Swag.AtomicValue!{u32}
    var parentFailed: Swag.AtomicValue!{u32}
    for path in 3_u32
    {
        var errorOutcome: Swag.Error
        catch leaveTaskScope(ref completed, ref succeeded, ref failed, ref parentFailed, path) into errorOutcome
        let error = errorOutcome.value()
        Swag.require((error != null) == (path == 2))
        Swag.require(completed.load() == path + 1)
        Swag.require(succeeded.load() == path + 1 and failed.load() == 0)
        Swag.require(parentFailed.load() == (path == 2 ? 1_u32 : 0_u32))
    }
}

// Array element destruction joins nested tasks too; no explicit wait is needed at either level.
#test
{
    var completed: Swag.AtomicValue!{u32}
    scope
    {
        var tasks: [16] Swag.Task
        for ref task in tasks
        {
            task.submit(func|ref completed|()
            {
                var child: Swag.Task
                child.submit(func|ref completed|() { completed.add(1) })
            })
        }
    }
    Swag.require(completed.load() == 16)
}

// Helping executes a different logical computation, even when the caller is unwinding.
#test
{
    var valid = false
    let ready = withBlockedWorkers(func|ref valid|()
    {
        var succeeded:    Swag.AtomicValue!{u32}
        var failed:       Swag.AtomicValue!{u32}
        var errorOutcome: Swag.Error
        catch joinWhileFailing(ref succeeded, ref failed) into errorOutcome
        let error = errorOutcome.value()
        valid = error != null and (error is ParentFailure)
        if valid
        {
            valid = assume cast(*const ParentFailure, error).value == 42
        }
        valid = valid and succeeded.load() == 1 and failed.load() == 0
    })
    Swag.require(ready)
    Swag.require(Swag.jit() or valid)
}

// Workers and joining callers race to claim nodes while several parents submit and reuse them.
#test
{
    var total: Swag.AtomicValue!{u32}
    parallel for |ref total| 16
    {
        var tasks: [8] Swag.Task
        for 16
        {
            for index in 8
            {
                tasks[index].submit(func|ref total, index|() { total.add(cast(u32, index) + 1) })
            }
            for index in 8
            {
                tasks[(index * 5) % 8].wait()
            }
        }
    }
    Swag.require(total.load() == 9216)
}

// Hold every worker on an external gate so only the calling thread can execute queued work.
// The caller opens the gate before joining the blockers; no pooled task must release a peer.
func withBlockedWorkers(body: func||())->bool
{
    if Swag.jit()
    {
        return true
    }

    Swag.setWorkerCount(2)
    let workers = Swag.workerCount()
    var mutex:    Swag.Mutex
    var gate:     Swag.Condition
    var open    = false
    var started:  Swag.AtomicValue!{u32}
    var blockers: [Swag.MaxWorkers] Swag.Task
    defer
    {
        mutex.lock()
        open = true
        mutex.unlock()
        gate.wakeAll()
        for index in workers
        {
            blockers[index].wait()
        }
    }

    for index in workers
    {
        blockers[index].submit(func|ref mutex, ref gate, ref open, ref started|()
        {
            mutex.lock()
            started.add(1)
            while not open
            {
                gate.wait(ref mutex)
            }
            mutex.unlock()
        })
    }

    for 5000
    {
        mutex.lock()
        let ready = started.load() == workers
        if not ready
        {
            discard gate.waitFor(ref mutex, 1)
        }
        mutex.unlock()
        if ready
        {
            body()
            return true
        }
    }
    return false
}

// Waiting under a lock must not run an unrelated task that needs that lock. tryLock records
// the reentrant execution instead of deadlocking the test on the old scheduler.
#test
{
    var invalid = false
    let ready   = withBlockedWorkers(func|ref invalid|()
    {
        var lock:      Swag.Mutex
        var premature: Swag.AtomicFlag
        var completed: Swag.AtomicValue!{u32}
        var target:    Swag.Task
        var unrelated: Swag.Task
        lock.lock()
        target.submit(func|ref completed|() { completed.add(1) })
        unrelated.submit(func|ref lock, ref premature|()
        {
            let acquired = lock.tryLock()
            if acquired
            {
                lock.unlock()
            }
            else
            {
                discard premature.raise()
            }
        })

        target.wait()
        lock.unlock()
        unrelated.wait()
        invalid = completed.load() != 1 or premature.isRaised()
    })
    Swag.require(ready)
    Swag.require(not invalid)
}

// Remove queued targets from the middle, tail, and head, then reuse their storage. No other
// task may run as a side effect of a wait, and every submitted node must still run once.
#test
{
    var invalid = false
    let ready   = withBlockedWorkers(func|ref invalid|()
    {
        var runs:     [5] Swag.AtomicValue!{u32}
        var tasks:    [5] Swag.Task
        var expected: [5] u32
        let order:    [5] u32 = [2, 0, 4, 1, 3]
        for 3
        {
            for index in 5
            {
                tasks[index].submit(func|ref runs, index|() { runs[index].add(1) })
            }
            for index in order
            {
                tasks[index].wait()
                expected[index] += 1
                for other in 5
                {
                    invalid = invalid or runs[other].load() != expected[other]
                }
            }
        }
    })
    Swag.require(ready)
    Swag.require(not invalid)
}

// Descendant-only joins and structured loops must progress even while every worker is busy.
#test
{
    var invalid = false
    let ready   = withBlockedWorkers(func|ref invalid|()
    {
        var total:  Swag.AtomicValue!{u32}
        var parent: Swag.Task
        parent.submit(func|ref total|()
        {
            var group: Swag.TaskGroup
            for 40
            {
                group.spawn(func|ref total|() { total.add(1) })
            }
        })
        parent.wait()
        parallel for |ref total| 7
        {
            parallel for |ref total| 5
            {
                total.add(1)
            }
        }
        invalid = total.load() != 75
    })
    Swag.require(ready)
    Swag.require(not invalid)
}
