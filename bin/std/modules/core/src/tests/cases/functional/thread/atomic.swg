#global if #command == Swag.CompilerCommand.Test
#global private

using Swag

#assert(not Reflection.canCopy(AtomicValue!{u32}))
#assert(not Reflection.canCopy(AtomicFlag))

struct AtomicCounterShared
{
    ready:       u32
    start:       u32
    done:        u32
    value:       u64
    previousSum: u64
}

func incrementAtomicCounter(thread: *const Threading.Thread)
{
    let shared = cast(*AtomicCounterShared, unwrap thread.userParam)
    discard Atomic.add(ref shared.ready, 1)
    while Atomic.get(ref shared.start) == 0
    {
        Threading.Thread.yield()
    }

    var previousSum = 0_u64
    for 10000
    {
        previousSum += Atomic.add(ref shared.value, 1)
    }

    discard Atomic.add(ref shared.previousSum, previousSum)
    discard Atomic.add(ref shared.done, 1)
}

#test
{
    const WorkerCount    = 4_u64
    const IterationCount = 10000_u64
    var shared:  AtomicCounterShared
    var threads: [WorkerCount] Threading.Thread

    for ref thread in threads
    {
        discard expect thread.init(ref incrementAtomicCounter, ref shared)
        discard expect thread.start()
    }

    while Atomic.get(ref shared.ready) != WorkerCount
    {
        Threading.Thread.yield()
    }

    discard Atomic.exchange(ref shared.start, 1)

    for ref thread in threads
    {
        thread.wait()
    }

    let expectedCount = WorkerCount * IterationCount
    Swag.require(Atomic.get(ref shared.value) == expectedCount)
    Swag.require(Atomic.get(ref shared.previousSum) == expectedCount * (expectedCount - 1) / 2)
    Swag.require(Atomic.get(ref shared.done) == WorkerCount)
}

#test
{
    var value: s8 = 1
    Swag.require(Atomic.add(ref value, 2) == 1)
    Swag.require(value == 3)
    Swag.require(Atomic.logicAnd(ref value, 1) == 3)
    Swag.require(value == 1)
    Swag.require(Atomic.logicOr(ref value, 4) == 1)
    Swag.require(value == 5)
    Swag.require(Atomic.logicXor(ref value, 6) == 5)
    Swag.require(value == 3)
    Swag.require(Atomic.exchange(ref value, 7) == 3)
    Swag.require(value == 7)
    Swag.require(Atomic.compareExchange(ref value, 7, 9) == 7)
    Swag.require(value == 9)
    Swag.require(Atomic.compareExchange(ref value, 7, 1) == 9)
    Swag.require(value == 9)
    Swag.require(Atomic.get(ref value) == 9)
    Atomic.set(ref value, 11)
    Swag.require(value == 11 and Atomic.get(ref value) == 11)
}

#test
{
    var value: s16 = 1
    Swag.require(Atomic.add(ref value, 2) == 1)
    Swag.require(value == 3)
    Swag.require(Atomic.logicAnd(ref value, 1) == 3)
    Swag.require(value == 1)
    Swag.require(Atomic.logicOr(ref value, 4) == 1)
    Swag.require(value == 5)
    Swag.require(Atomic.logicXor(ref value, 6) == 5)
    Swag.require(value == 3)
    Swag.require(Atomic.exchange(ref value, 7) == 3)
    Swag.require(value == 7)
    Swag.require(Atomic.compareExchange(ref value, 7, 9) == 7)
    Swag.require(value == 9)
    Swag.require(Atomic.compareExchange(ref value, 7, 1) == 9)
    Swag.require(value == 9)
    Swag.require(Atomic.get(ref value) == 9)
    Atomic.set(ref value, 11)
    Swag.require(value == 11 and Atomic.get(ref value) == 11)
}

#test
{
    var value: s32 = 1
    Swag.require(Atomic.add(ref value, 2) == 1)
    Swag.require(value == 3)
    Swag.require(Atomic.logicAnd(ref value, 1) == 3)
    Swag.require(value == 1)
    Swag.require(Atomic.logicOr(ref value, 4) == 1)
    Swag.require(value == 5)
    Swag.require(Atomic.logicXor(ref value, 6) == 5)
    Swag.require(value == 3)
    Swag.require(Atomic.exchange(ref value, 7) == 3)
    Swag.require(value == 7)
    Swag.require(Atomic.compareExchange(ref value, 7, 9) == 7)
    Swag.require(value == 9)
    Swag.require(Atomic.compareExchange(ref value, 7, 1) == 9)
    Swag.require(value == 9)
    Swag.require(Atomic.get(ref value) == 9)
    Atomic.set(ref value, 11)
    Swag.require(value == 11 and Atomic.get(ref value) == 11)
}

#test
{
    var value: s64 = 1
    Swag.require(Atomic.add(ref value, 2) == 1)
    Swag.require(value == 3)
    Swag.require(Atomic.logicAnd(ref value, 1) == 3)
    Swag.require(value == 1)
    Swag.require(Atomic.logicOr(ref value, 4) == 1)
    Swag.require(value == 5)
    Swag.require(Atomic.logicXor(ref value, 6) == 5)
    Swag.require(value == 3)
    Swag.require(Atomic.exchange(ref value, 7) == 3)
    Swag.require(value == 7)
    Swag.require(Atomic.compareExchange(ref value, 7, 9) == 7)
    Swag.require(value == 9)
    Swag.require(Atomic.compareExchange(ref value, 7, 1) == 9)
    Swag.require(value == 9)
    Swag.require(Atomic.get(ref value) == 9)
    Atomic.set(ref value, 11)
    Swag.require(value == 11 and Atomic.get(ref value) == 11)
}

#test
{
    var value: u8 = 1
    Swag.require(Atomic.add(ref value, 2) == 1)
    Swag.require(value == 3)
    Swag.require(Atomic.logicAnd(ref value, 1) == 3)
    Swag.require(value == 1)
    Swag.require(Atomic.logicOr(ref value, 4) == 1)
    Swag.require(value == 5)
    Swag.require(Atomic.logicXor(ref value, 6) == 5)
    Swag.require(value == 3)
    Swag.require(Atomic.exchange(ref value, 7) == 3)
    Swag.require(value == 7)
    Swag.require(Atomic.compareExchange(ref value, 7, 9) == 7)
    Swag.require(value == 9)
    Swag.require(Atomic.compareExchange(ref value, 7, 1) == 9)
    Swag.require(value == 9)
    Swag.require(Atomic.get(ref value) == 9)
    Atomic.set(ref value, 11)
    Swag.require(value == 11 and Atomic.get(ref value) == 11)
}

#test
{
    var value: u16 = 1
    Swag.require(Atomic.add(ref value, 2) == 1)
    Swag.require(value == 3)
    Swag.require(Atomic.logicAnd(ref value, 1) == 3)
    Swag.require(value == 1)
    Swag.require(Atomic.logicOr(ref value, 4) == 1)
    Swag.require(value == 5)
    Swag.require(Atomic.logicXor(ref value, 6) == 5)
    Swag.require(value == 3)
    Swag.require(Atomic.exchange(ref value, 7) == 3)
    Swag.require(value == 7)
    Swag.require(Atomic.compareExchange(ref value, 7, 9) == 7)
    Swag.require(value == 9)
    Swag.require(Atomic.compareExchange(ref value, 7, 1) == 9)
    Swag.require(value == 9)
    Swag.require(Atomic.get(ref value) == 9)
    Atomic.set(ref value, 11)
    Swag.require(value == 11 and Atomic.get(ref value) == 11)
}

#test
{
    var value: u32 = 1
    Swag.require(Atomic.add(ref value, 2) == 1)
    Swag.require(value == 3)
    Swag.require(Atomic.logicAnd(ref value, 1) == 3)
    Swag.require(value == 1)
    Swag.require(Atomic.logicOr(ref value, 4) == 1)
    Swag.require(value == 5)
    Swag.require(Atomic.logicXor(ref value, 6) == 5)
    Swag.require(value == 3)
    Swag.require(Atomic.exchange(ref value, 7) == 3)
    Swag.require(value == 7)
    Swag.require(Atomic.compareExchange(ref value, 7, 9) == 7)
    Swag.require(value == 9)
    Swag.require(Atomic.compareExchange(ref value, 7, 1) == 9)
    Swag.require(value == 9)
    Swag.require(Atomic.get(ref value) == 9)
    Atomic.set(ref value, 11)
    Swag.require(value == 11 and Atomic.get(ref value) == 11)
}

#test
{
    var value: u64 = 1
    Swag.require(Atomic.add(ref value, 2) == 1)
    Swag.require(value == 3)
    Swag.require(Atomic.logicAnd(ref value, 1) == 3)
    Swag.require(value == 1)
    Swag.require(Atomic.logicOr(ref value, 4) == 1)
    Swag.require(value == 5)
    Swag.require(Atomic.logicXor(ref value, 6) == 5)
    Swag.require(value == 3)
    Swag.require(Atomic.exchange(ref value, 7) == 3)
    Swag.require(value == 7)
    Swag.require(Atomic.compareExchange(ref value, 7, 9) == 7)
    Swag.require(value == 9)
    Swag.require(Atomic.compareExchange(ref value, 7, 1) == 9)
    Swag.require(value == 9)
    Swag.require(Atomic.get(ref value) == 9)
    Atomic.set(ref value, 11)
    Swag.require(value == 11 and Atomic.get(ref value) == 11)
}

#test
{
    var flag: Swag.AtomicFlag
    Swag.require(not flag.isRaised())
    Swag.require(flag.raise())
    Swag.require(flag.isRaised())
    Swag.require(not flag.raise())

    flag.reset()
    Swag.require(not flag.isRaised())
    Swag.require(flag.raise())
}
