#global private

func expectedValue(index, rounds: u64)->u64
{
    var value = index + 1
    for _ in rounds
    {
        value ^= value << 13
        value ^= value >> 7
        value ^= value << 17
    }
    return value
}

func fillBalanced(values: [..] u64, visits: [..] Swag.AtomicValue!{u32}, begin, heavyBegin, heavyEnd: u64)
{
    parallel for |values, visits, begin, heavyBegin, heavyEnd| index in begin until begin + values.count
    {
        let offset = index - begin
        let rounds = offset >= heavyBegin and offset < heavyEnd ? 4096_u64 : 128_u64
        values[offset] = expectedValue(offset, rounds)
        visits[offset].add(1)
    }
}

// Odd bounds leave a short final block; a cursor reaching U64.Max must stop without wrapping.
// Reuse the body with the expensive region at either end and with different borrowed arrays.
#test
{
    Swag.setWorkerCount(4)
    for pass in 3
    {
        var values: [2053] u64
        var visits: [2053] Swag.AtomicValue!{u32}
        let heavyBegin = pass == 0 ? 0_u64 : 1796_u64
        let heavyEnd   = heavyBegin + 257
        let begin      = pass == 2 ? Swag.U64.Max - values.count : 19_u64
        fillBalanced(values, visits, begin, heavyBegin, heavyEnd)
        for index in cast(u32, values.count)
        {
            let rounds = index >= heavyBegin and index < heavyEnd ? 4096_u64 : 128_u64
            Swag.require(visits[index].load() == 1)
            Swag.require(values[index] == expectedValue(index, rounds))
        }
    }
}

struct BalanceFailure { index: u64 }

// A failed block can leave partial effects. All published effects and cleanup must finish
// before the caller catches the error, and no block may visit an index twice.
#test
{
    var visits:       [2053] Swag.AtomicValue!{u32}
    var entered:      Swag.AtomicValue!{u32}
    var left:         Swag.AtomicValue!{u32}
    var errorOutcome: Swag.Error
    catch parallel for |ref visits, ref entered, ref left| index in visits.count
    {
        entered.add(1)
        defer left.add(1)
        visits[index].add(1)
        let value = expectedValue(index, 4096)
        if index == 1796
        {
            fail BalanceFailure{value}
        }
    } into errorOutcome
    let error = errorOutcome.value()
    Swag.require(error != null and (error is BalanceFailure))
    Swag.require(assume cast(*const BalanceFailure, error).index == expectedValue(1796, 4096))
    Swag.require(entered.load() == left.load())
    Swag.require(visits[1796].load() == 1)
    for visit in visits
    {
        Swag.require(visit.load() <= 1)
    }
}
