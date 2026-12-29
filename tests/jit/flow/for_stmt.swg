#global private

using Swag

struct CountedLoop
{
    count: u64
}

struct FixedCountedLoop {}

struct StringRefIndexBox
{
    rows: [2] string
}

impl CountedLoop
{
    mtd opCount() => me.count
}

impl FixedCountedLoop
{
    mtd opCount() => 4_u64
}

impl StringRefIndexBox
{
    mtd opIndex(index: s32)->*string
    {
        return ref .rows[index]
    }

    mtd const opIndex(index: s32)->*const string
    {
        return ref .rows[index]
    }
}

#test
{
    func countedLoop()->s32
    {
        var acc: s32 = 0
        for _ in 10
        {
            acc += 6
        }
        return acc
    }

    const V = #run countedLoop()
    #assert(V == 60)
}

#test
{
    func rangeLoopWithControl()->s32
    {
        var acc: s32 = 0
        for i in 0 to 10
        {
            if i == 2
            {
                continue
            }
            if i == 7
            {
                break
            }
            acc += cast(s32, i)
        }

        return acc
    }

    const V = #run rangeLoopWithControl()
    #assert(V == 19)
}

#test
{
    func arrayCountLoop()->s32
    {
        var arr: [4] s32 = [2, 4, 6, 8]
        var acc: s32     = 0
        for index in arr.count
        {
            acc += arr[index] * cast(s32, (index + 1))
        }

        return acc
    }

    const V = #run arrayCountLoop()
    #assert(V == 60)
}

#test
{
    func reverseRangeLoop()->s32
    {
        var acc: s32 = 0
        for i in rangeTo(1, 4).reversed()
        {
            acc = acc * 10 + cast(s32, i)
        }

        return acc
    }

    const V = #run reverseRangeLoop()
    #assert(V == 4321)
}

#test
{
    func loopIndexVisibleThroughSwitch()->s32
    {
        var acc: s32 = 0
        for i in 1 to 3
        {
            switch i
            {
            case 1:
                acc += cast(s32, i)
            default:
                acc += cast(s32, i)
            }
        }

        return acc
    }

    const V = #run loopIndexVisibleThroughSwitch()
    #assert(V == 6)
}

#test
{
    func structCountLoop(value: CountedLoop)->s32
    {
        var acc: s32 = 0
        for _ in value
        {
            acc += 1
        }
        return acc
    }

    const V0 = #run structCountLoop(CountedLoop{4})
    const V1 = #run structCountLoop(CountedLoop{0})
    #assert(V0 == 4)
    #assert(V1 == 0)
}

#test
{
    func fixedStructCountLoop()->s32
    {
        let value    = FixedCountedLoop{}
        var acc: s32 = 0
        for _ in value
        {
            acc += 1
        }
        return acc
    }

    const V = #run fixedStructCountLoop()
    #assert(V == 4)
}

#test
{
    func fixedStructIndexedLoop()->s32
    {
        let value    = FixedCountedLoop{}
        var acc: s32 = 0
        for i in value.count
        {
            acc += cast(s32, i)
        }
        return acc
    }

    const V = #run fixedStructIndexedLoop()
    #assert(V == 6)
}

#test
{
    func indexedStringLoop()->s32
    {
        var box = StringRefIndexBox{rows: ["10110", "00100"]}
        var sum = 0
        for i in (deref box[0]).count
        {
            sum += cast(s32, i)
        }
        return sum
    }

    const V = #run indexedStringLoop()
    #assert(V == 10)
}

#test
{
    func continueFromSwitchCaseInLoop()->s32
    {
        var total: s32 = 0
        for i in 1 to 5
        {
            switch i
            {
            case 2, 4:
                continue
            }
            total += cast(s32, i)
        }
        return total
    }

    const V = #run continueFromSwitchCaseInLoop()
    #assert(V == 9)
}
