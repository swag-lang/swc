#global private

struct LoopFailure
{
    index: u64
    data:  [32] u64
}

var copiedErrorDrops: [16] Swag.AtomicValue!{u32}

struct CopiedLoopFailure
{
    generation: u32
}

impl CopiedLoopFailure
{
    mtd opPostCopy() { .generation += 1 }
    mtd opDrop() { copiedErrorDrops[.generation].add(1) }
}

func failCopied() fail
{
    fail CopiedLoopFailure{}
}

// Error transport owns a copy and releases it after re-raising on the caller.
#test
{
    var serialErrorOutcome: Swag.Error
    catch failCopied() into serialErrorOutcome
    let serialError = serialErrorOutcome.value()
    Swag.require(serialError != null and (serialError is CopiedLoopFailure))
    let serialGeneration = assume cast(*const CopiedLoopFailure, serialError).generation
    for ref drops in copiedErrorDrops
    {
        drops.store(0)
    }

    var errorOutcome: Swag.Error
    catch parallel for || 1
    {
        try failCopied()
    } into errorOutcome
    let error = errorOutcome.value()
    Swag.require(error != null and (error is CopiedLoopFailure))
    let generation = assume cast(*const CopiedLoopFailure, error).generation
    Swag.require(generation == serialGeneration + 2)
    Swag.require(copiedErrorDrops[serialGeneration + 1].load() == 1)
}

func failAt(index: u64) fail
{
    var error: LoopFailure
    error.index = index
    for slot in 32_u32
    {
        error.data[slot] = index * 100 + slot
    }
    fail error
}

func fillFallible(values: [..] u64, fault: u64, unwound: *Swag.AtomicValue!{u32}) fail
{
    defer #fail unwound.add(1)
    try parallel for |values, fault| index in values.count
    {
        if index == fault
        {
            try failAt(index)
        }
        values[index] += index + 1
    }
}

// Success, empty input and a failure all use the same body and borrowed destination.
#test
{
    var values:  [257] u64
    var unwound: Swag.AtomicValue!{u32}
    expect fillFallible(values, Swag.U64.Max, ref unwound)
    for index in 257_u32
    {
        Swag.require(values[index] == index + 1)
    }
    Swag.require(unwound.load() == 0)

    var errorOutcome: Swag.Error
    catch fillFallible(values, 128, ref unwound) into errorOutcome
    let error = errorOutcome.value()
    Swag.require(error != null and (error is LoopFailure))
    let detail = assume cast(*const LoopFailure, error)
    Swag.require(detail.index == 128)
    for slot in 32_u32
    {
        Swag.require(detail.data[slot] == 12800 + slot)
    }
    Swag.require(unwound.load() == 1)
    Swag.require(values[128] == 129)

    var emptyErrorOutcome: Swag.Error
    catch parallel for || index in 0
    {
        try failAt(index)
    } into emptyErrorOutcome
    let emptyError = emptyErrorOutcome.value()
    Swag.require(emptyError == null)
}

// Every active body has left before the error escapes, including its failure defers.
#test
{
    Swag.setWorkerCount(4)
    var active:       Swag.AtomicValue!{u32}
    var finished:     Swag.AtomicValue!{u32}
    var errorOutcome: Swag.Error
    catch parallel for |ref active, ref finished| index in 1024
    {
        active.add(1)
        defer active.sub(1)
        defer #fail finished.add(1)
        try failAt(index)
    } into errorOutcome
    let error = errorOutcome.value()
    Swag.require(error != null and (error is LoopFailure))
    Swag.require(active.load() == 0 and finished.load() > 0)
    let detail = assume cast(*const LoopFailure, error)
    Swag.require(detail.index < 1024)
    for slot in 32_u32
    {
        Swag.require(detail.data[slot] == detail.index * 100 + slot)
    }
}

// Catch handlers run once on the caller, and handled failures do not poison a later loop.
#test
{
    var handled = 0_u32
    catch parallel for || index in 1
    {
        try failAt(index)
    }
    {
        handled += 1
    }
    Swag.require(handled == 1)

    var values: [17] u64
    expect parallel for |ref values| index in 17
    {
        values[index] = index + 1
    }
    for index in 17_u32
    {
        Swag.require(values[index] == index + 1)
    }
}

// Nested failures cross two joins; both loops retain their captured frames through cleanup.
#test
{
    var active:       Swag.AtomicValue!{u32}
    var errorOutcome: Swag.Error
    catch parallel for |ref active| row in 8
    {
        active.add(1)
        defer active.sub(1)
        try parallel for |row| column in 8
        {
            if column == 3
            {
                try failAt(row * 8 + column)
            }
        }
    } into errorOutcome
    let error = errorOutcome.value()
    Swag.require(active.load() == 0)
    Swag.require(error != null and (error is LoopFailure))
    let detail = assume cast(*const LoopFailure, error)
    Swag.require(detail.index < 64 and detail.index % 8 == 3)
}

// Concurrent callers share a body profile, but never an error owner or captured destination.
#test
{
    var results: [8] u64
    scope
    {
        var group: Swag.TaskGroup
        for row in 8_u32
        {
            group.spawn(func|ref results, row|()
            {
                var errorOutcome: Swag.Error
                catch parallel for |row| index in 257
                {
                    if index == 128
                    {
                        try failAt(row * 1000 + index)
                    }
                } into errorOutcome
                let error = errorOutcome.value()
                if error != null and (error is LoopFailure)
                {
                    results[row] = assume cast(*const LoopFailure, error).index
                }
            })
        }
    }
    for row in 8_u32
    {
        Swag.require(results[row] == row * 1000 + 128)
    }
}
