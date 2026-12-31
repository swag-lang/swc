#global private
#global #[Swag.Safety(.ValueBorrow, true)]

struct Small { bytes: [96] u8 }
struct Large { bytes: [2048] u8 }

#[Swag.NoInline]
func readSmall(value: Small)->u8 => value.bytes[95]

#[Swag.NoInline]
func writeSmall(value: Small, target: *Small)->u8
{
    let inner = readSmall(value)
    Swag.assert(inner == 0)
    target.bytes[95] = 7
    return value.bytes[95]
}

#[Swag.NoInline]
func writeLarge(value: Large, target: *Large)->u8
{
    target.bytes[2047] = 11
    return value.bytes[2047]
}

// Workers register overlapping inner/outer borrows while other workers remove theirs.
// Each failed write must still be caught; panic cleanup must leave no stale filter cells.
#test
{
    let previous = Swag.workerCount()
    Swag.setWorkerCount(4)
    defer Swag.setWorkerCount(previous)

    parallel for 128
    {
        var small: Small
        var other: Small
        let observed = writeSmall(small, ref other)
        Swag.require(observed == 0 and other.bytes[95] == 7)
        let caught = Swag.catchPanic(func|ref small|() { discard writeSmall(small, ref small) })
        Swag.require(caught.raised and small.bytes[95] == 0)
        small.bytes[95] = 13
        Swag.require(small.bytes[95] == 13)
    }
}

// Wide ranges and unrelated short ranges share the same writer lock and epoch.
#test
{
    let previous = Swag.workerCount()
    Swag.setWorkerCount(4)
    defer Swag.setWorkerCount(previous)

    parallel for 128
    {
        var large: Large
        var other: Large
        let observed = writeLarge(large, ref other)
        Swag.require(observed == 0 and other.bytes[2047] == 11)
        let caught = Swag.catchPanic(func|ref large|() { discard writeLarge(large, ref large) })
        Swag.require(caught.raised and large.bytes[2047] == 0)
        large.bytes[2047] = 17
        Swag.require(large.bytes[2047] == 17)
    }
}

var shared: [512] Small

// Values of several threads share the same pages, and even the same block of 64 bytes. What one thread gives back leaves
// those of the others held, and a stopped write inside a held value leaves the outer one held.
#test
{
    let previous = Swag.workerCount()
    Swag.setWorkerCount(4)
    defer Swag.setWorkerCount(previous)

    parallel for i in shared.count
    {
        for round in 16
        {
            let own    = ref shared[i]
            let caught = Swag.catchPanic(func|own|() { discard writeTwice(deref own, own) })
            Swag.require(caught.raised and own.bytes[95] == 0)
            own.bytes[0] = cast(u8, round)
            Swag.require(own.bytes[0] == round)
        }
    }
}

// Both writes must stop: the first one inside its own 'catchPanic', the second one after it.
#[Swag.NoInline]
func writeTwice(value: Small, target: *Small)->u8
{
    let caught = Swag.catchPanic(func|target|() { discard writeSmall(deref target, target) })
    Swag.require(caught.raised and target.bytes[95] == 0)
    target.bytes[95] = 9
    return value.bytes[95]
}

struct SharedBorrow
{
    small:   Small
    large:   Large
    ready:   Swag.Semaphore
    release: Swag.Semaphore
}

#[Swag.NoInline]
func holdAcrossThreads(small: Small, large: Large, state: *SharedBorrow)->u64
{
    state.ready.release()
    state.release.acquire()
    return cast(u64, small.bytes[95]) + large.bytes[2047]
}

// The writer is a different thread from the borrower. Both short and wide ranges must
// remain protected, then allow writes after their owner returns.
#test
{
    // The JIT runs tasks inline, so it cannot rendezvous with its submitting thread.
    if Swag.jit()
    {
        return
    }
    Swag.startWorkers()
    var state: SharedBorrow
    var task:  Swag.Task!{u64}
    task.submit(func|ref state|() => holdAcrossThreads(state.small, state.large, ref state))
    state.ready.acquire()
    let small = Swag.catchPanic(func|ref state|() { state.small.bytes[95] = 7 })
    let large = Swag.catchPanic(func|ref state|() { state.large.bytes[2047] = 11 })
    state.release.release()
    let result = expect task.take()
    Swag.require(small.raised and large.raised and result == 0)
    Swag.require(isBorrowReport(small.message()))
    Swag.require(isBorrowReport(large.message()))
    state.small.bytes[95]   = 13
    state.large.bytes[2047] = 17
    Swag.require(state.small.bytes[95] == 13 and state.large.bytes[2047] == 17)
}

// The report starts with the write and the borrow: 'catchPanic' keeps 256 bytes of it.
func isBorrowReport(message: string)->bool
{
    const Prefix = "write of "
    const Middle = " bytes borrowed by "
    if message.count < Prefix.count or Swag.memcmp(message.buffer, Prefix.buffer, Prefix.count) != 0
    {
        return false
    }

    for i in message.count - Middle.count + 1
    {
        if Swag.memcmp(message.buffer + i, Middle.buffer, Middle.count) == 0
        {
            return true
        }
    }

    return false
}
