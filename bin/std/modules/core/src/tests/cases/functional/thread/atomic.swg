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

func incrementAtomicCounter(thread: const *Threading.Thread)
{
    let shared = cast(*AtomicCounterShared, unwrap thread.userParam)
    discard Atomic.add(&shared.ready, 1)
    while Atomic.get(&shared.start) == 0
    {
        Threading.Thread.yield()
    }

    var previousSum = 0_u64
    for 10000
    {
        previousSum += Atomic.add(&shared.value, 1)
    }

    discard Atomic.add(&shared.previousSum, previousSum)
    discard Atomic.add(&shared.done, 1)
}

#test
{
    const WorkerCount    = 4_u64
    const IterationCount = 10000_u64
    var shared:  AtomicCounterShared
    var threads: [WorkerCount] Threading.Thread

    for &thread in threads
    {
        discard expect thread.init(&incrementAtomicCounter, &shared)
        discard expect thread.start()
    }

    while Atomic.get(&shared.ready) != WorkerCount
    {
        Threading.Thread.yield()
    }

    discard Atomic.exchange(&shared.start, 1)

    for &thread in threads
    {
        thread.wait()
    }

    let expectedCount = WorkerCount * IterationCount
    Swag.require(Atomic.get(&shared.value) == expectedCount)
    Swag.require(Atomic.get(&shared.previousSum) == expectedCount * (expectedCount - 1) / 2)
    Swag.require(Atomic.get(&shared.done) == WorkerCount)
}

#test
{
    var value: s8 = 1
    Swag.require(Atomic.add(&value, 2) == 1)
    Swag.require(value == 3)
    Swag.require(Atomic.logicAnd(&value, 1) == 3)
    Swag.require(value == 1)
    Swag.require(Atomic.logicOr(&value, 4) == 1)
    Swag.require(value == 5)
    Swag.require(Atomic.logicXor(&value, 6) == 5)
    Swag.require(value == 3)
    Swag.require(Atomic.exchange(&value, 7) == 3)
    Swag.require(value == 7)
    Swag.require(Atomic.compareExchange(&value, 7, 9) == 7)
    Swag.require(value == 9)
    Swag.require(Atomic.compareExchange(&value, 7, 1) == 9)
    Swag.require(value == 9)
    Swag.require(Atomic.get(&value) == 9)
    Atomic.set(&value, 11)
    Swag.require(value == 11 and Atomic.get(&value) == 11)
}

#test
{
    var value: s16 = 1
    Swag.require(Atomic.add(&value, 2) == 1)
    Swag.require(value == 3)
    Swag.require(Atomic.logicAnd(&value, 1) == 3)
    Swag.require(value == 1)
    Swag.require(Atomic.logicOr(&value, 4) == 1)
    Swag.require(value == 5)
    Swag.require(Atomic.logicXor(&value, 6) == 5)
    Swag.require(value == 3)
    Swag.require(Atomic.exchange(&value, 7) == 3)
    Swag.require(value == 7)
    Swag.require(Atomic.compareExchange(&value, 7, 9) == 7)
    Swag.require(value == 9)
    Swag.require(Atomic.compareExchange(&value, 7, 1) == 9)
    Swag.require(value == 9)
    Swag.require(Atomic.get(&value) == 9)
    Atomic.set(&value, 11)
    Swag.require(value == 11 and Atomic.get(&value) == 11)
}

#test
{
    var value: s32 = 1
    Swag.require(Atomic.add(&value, 2) == 1)
    Swag.require(value == 3)
    Swag.require(Atomic.logicAnd(&value, 1) == 3)
    Swag.require(value == 1)
    Swag.require(Atomic.logicOr(&value, 4) == 1)
    Swag.require(value == 5)
    Swag.require(Atomic.logicXor(&value, 6) == 5)
    Swag.require(value == 3)
    Swag.require(Atomic.exchange(&value, 7) == 3)
    Swag.require(value == 7)
    Swag.require(Atomic.compareExchange(&value, 7, 9) == 7)
    Swag.require(value == 9)
    Swag.require(Atomic.compareExchange(&value, 7, 1) == 9)
    Swag.require(value == 9)
    Swag.require(Atomic.get(&value) == 9)
    Atomic.set(&value, 11)
    Swag.require(value == 11 and Atomic.get(&value) == 11)
}

#test
{
    var value: s64 = 1
    Swag.require(Atomic.add(&value, 2) == 1)
    Swag.require(value == 3)
    Swag.require(Atomic.logicAnd(&value, 1) == 3)
    Swag.require(value == 1)
    Swag.require(Atomic.logicOr(&value, 4) == 1)
    Swag.require(value == 5)
    Swag.require(Atomic.logicXor(&value, 6) == 5)
    Swag.require(value == 3)
    Swag.require(Atomic.exchange(&value, 7) == 3)
    Swag.require(value == 7)
    Swag.require(Atomic.compareExchange(&value, 7, 9) == 7)
    Swag.require(value == 9)
    Swag.require(Atomic.compareExchange(&value, 7, 1) == 9)
    Swag.require(value == 9)
    Swag.require(Atomic.get(&value) == 9)
    Atomic.set(&value, 11)
    Swag.require(value == 11 and Atomic.get(&value) == 11)
}

#test
{
    var value: u8 = 1
    Swag.require(Atomic.add(&value, 2) == 1)
    Swag.require(value == 3)
    Swag.require(Atomic.logicAnd(&value, 1) == 3)
    Swag.require(value == 1)
    Swag.require(Atomic.logicOr(&value, 4) == 1)
    Swag.require(value == 5)
    Swag.require(Atomic.logicXor(&value, 6) == 5)
    Swag.require(value == 3)
    Swag.require(Atomic.exchange(&value, 7) == 3)
    Swag.require(value == 7)
    Swag.require(Atomic.compareExchange(&value, 7, 9) == 7)
    Swag.require(value == 9)
    Swag.require(Atomic.compareExchange(&value, 7, 1) == 9)
    Swag.require(value == 9)
    Swag.require(Atomic.get(&value) == 9)
    Atomic.set(&value, 11)
    Swag.require(value == 11 and Atomic.get(&value) == 11)
}

#test
{
    var value: u16 = 1
    Swag.require(Atomic.add(&value, 2) == 1)
    Swag.require(value == 3)
    Swag.require(Atomic.logicAnd(&value, 1) == 3)
    Swag.require(value == 1)
    Swag.require(Atomic.logicOr(&value, 4) == 1)
    Swag.require(value == 5)
    Swag.require(Atomic.logicXor(&value, 6) == 5)
    Swag.require(value == 3)
    Swag.require(Atomic.exchange(&value, 7) == 3)
    Swag.require(value == 7)
    Swag.require(Atomic.compareExchange(&value, 7, 9) == 7)
    Swag.require(value == 9)
    Swag.require(Atomic.compareExchange(&value, 7, 1) == 9)
    Swag.require(value == 9)
    Swag.require(Atomic.get(&value) == 9)
    Atomic.set(&value, 11)
    Swag.require(value == 11 and Atomic.get(&value) == 11)
}

#test
{
    var value: u32 = 1
    Swag.require(Atomic.add(&value, 2) == 1)
    Swag.require(value == 3)
    Swag.require(Atomic.logicAnd(&value, 1) == 3)
    Swag.require(value == 1)
    Swag.require(Atomic.logicOr(&value, 4) == 1)
    Swag.require(value == 5)
    Swag.require(Atomic.logicXor(&value, 6) == 5)
    Swag.require(value == 3)
    Swag.require(Atomic.exchange(&value, 7) == 3)
    Swag.require(value == 7)
    Swag.require(Atomic.compareExchange(&value, 7, 9) == 7)
    Swag.require(value == 9)
    Swag.require(Atomic.compareExchange(&value, 7, 1) == 9)
    Swag.require(value == 9)
    Swag.require(Atomic.get(&value) == 9)
    Atomic.set(&value, 11)
    Swag.require(value == 11 and Atomic.get(&value) == 11)
}

#test
{
    var value: u64 = 1
    Swag.require(Atomic.add(&value, 2) == 1)
    Swag.require(value == 3)
    Swag.require(Atomic.logicAnd(&value, 1) == 3)
    Swag.require(value == 1)
    Swag.require(Atomic.logicOr(&value, 4) == 1)
    Swag.require(value == 5)
    Swag.require(Atomic.logicXor(&value, 6) == 5)
    Swag.require(value == 3)
    Swag.require(Atomic.exchange(&value, 7) == 3)
    Swag.require(value == 7)
    Swag.require(Atomic.compareExchange(&value, 7, 9) == 7)
    Swag.require(value == 9)
    Swag.require(Atomic.compareExchange(&value, 7, 1) == 9)
    Swag.require(value == 9)
    Swag.require(Atomic.get(&value) == 9)
    Atomic.set(&value, 11)
    Swag.require(value == 11 and Atomic.get(&value) == 11)
}

#test
{
    var value: AtomicValue!{s32}
    Swag.require(value.load() == 0)
    Swag.require(value.loadAcquire() == 0)
    Swag.require(value.loadRelaxed() == 0)

    value.store(5)
    Swag.require(value.load() == 5)

    let exchanged = value.exchange(7)
    Swag.require(exchanged == 5 and value.load() == 7)

    let matched = value.compareExchange(7, 9)
    Swag.require(matched == 7 and value.load() == 9)

    let unmatched = value.compareExchange(7, 1)
    Swag.require(unmatched == 9 and value.load() == 9)

    let added = value.add(3)
    Swag.require(added == 9 and value.load() == 12)

    let subtracted = value.sub(4)
    Swag.require(subtracted == 12 and value.load() == 8)

    let andValue = value.bitAnd(10)
    Swag.require(andValue == 8 and value.load() == 8)

    let orValue = value.bitOr(3)
    Swag.require(orValue == 8 and value.load() == 11)

    let xorValue = value.bitXor(6)
    Swag.require(xorValue == 11 and value.load() == 13)

    value.storeRelease(17)
    Swag.require(value.loadAcquire() == 17)

    value.storeRelaxed(19)
    Swag.require(value.loadRelaxed() == 19)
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
