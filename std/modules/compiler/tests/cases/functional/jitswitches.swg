#global private
#global #[Swag.StrictSafety]

using Core

// Tells what the tests of a switch look like.
private enum SwitchShape
{
    Dense
    Ranges
    Spread         // Further from each other, but each one leaves the main path
    Masked         // Each test holds for two values
    Sparse         // Too large for a table
    Few            // Too few tests
    SameTarget     // Two targets only
    Written        // A test changes the integer
    Storing        // A test writes memory
}

private const FirstKept = SwitchShape.Sparse
private const TestCount = 9_u32

// The bit that the masked tests ignore.
private const IgnoredBit = 4_u64

// The values from `first`, `count` of them, that lead to one case.
private struct CaseRange
{
    first: u64
    count: u32
}

// Adds a function that makes the tests of `ranges` one after the other on each number of an array, and
// gives a different sum for each path.
//
// The parameters are the array and the number of elements, which is not zero.
private func addSwitch(module: *IrModule, type: IrType, shape: SwitchShape, ranges: [..] const CaseRange)
{
    var b       = IrWriter.start(module, "switch", .I64, [.I64, .I64])
    let loop    = b.addBlock()
    let next    = b.addBlock()
    let done    = b.addBlock()
    let shared  = b.addBlock()
    let slot    = b.op(.SlotAddress, .I64, b.slot(8))
    let index   = b.value(.I64)
    let sum     = b.value(.I64)
    let integer = b.value(type)
    b.store(.I64, slot, b.integer(.I64, 0))
    b.copy(index, b.integer(.I64, 0))
    b.copy(sum, b.integer(.I64, 1))
    b.jump(loop)

    b.begin(loop)
    let scaled = b.op(.Shl, .I64, index, b.integer(.I64, 3))
    b.copy(integer, b.op(.Load, type, b.op(.Add, .I64, 0, scaled)))
    for range, i in ranges
    {
        let own    = b.addBlock()
        let other  = b.addBlock()
        let first  = b.integer(type, cast #bit(s64, range.first))
        let number = cast(s64, i) + 2
        if i == 2 and shape == .Written
        {
            b.copy(integer, b.op(.Add, type, integer, b.integer(type, 1)))
        }

        if i == 2 and shape == .Storing
        {
            b.store(.I64, slot, sum)
        }

        let kept     = b.integer(type, cast #bit(s64, ~IgnoredBit))
        let isInside = shape == .Masked ? b.op(.Eq, type, b.op(.And, type, integer, kept), b.integer(type, cast #bit(s64, range.first & ~IgnoredBit)))
                       : range.count == 1 ? b.op(.Eq, type, integer, first)
                       : b.op(.LtU, type, b.op(.Sub, type, integer, first), b.integer(type, range.count))
        b.branch(isInside, shape == .SameTarget ? shared : own, other)
        b.begin(own)
        let op: IrOp = i % 3 == 0 ? .Mul : i % 3 == 1 ? .Xor : .Add
        b.copy(sum, b.op(op, .I64, sum, b.integer(.I64, number * 2 + 1)))
        b.jump(next)
        b.begin(other)
    }

    b.jump(next)
    b.begin(shared)
    b.copy(sum, b.op(.Mul, .I64, sum, b.integer(.I64, 5)))
    b.jump(next)

    b.begin(next)
    let more = b.op(.Mul, .I64, sum, b.integer(.I64, 33))
    b.copy(sum, b.op(.Add, .I64, more, b.op(.Load, .I64, slot)))
    b.nextTurn(index, 1, loop, done)
    b.ret(sum)
    Swag.require(verifyModule(module).isValid())
}

// Returns what the function that [[addSwitch]] writes must return.
private func follow(type: IrType, shape: SwitchShape, ranges: [..] const CaseRange, numbers: [..] const u64)->u64
{
    let mask   = X64.zeroExtend(type, Swag.U64.Max)
    var sum    = 1_u64
    var stored = 0_u64
    for number in numbers
    {
        var integer = number & mask
        for range, i in ranges
        {
            if i == 2 and shape == .Written
            {
                integer = (integer + #wrap 1) & mask
            }

            if i == 2 and shape == .Storing
            {
                stored = sum
            }

            let isInside = shape == .Masked ? (integer & ~IgnoredBit) == (range.first & ~IgnoredBit)
                           : ((integer - #wrap range.first) & mask) < range.count
            if not isInside
            {
                continue
            }

            let constant = (cast(u64, i) + 2) * 2 + 1
            if shape == .SameTarget
            {
                sum = sum * #wrap 5
            }
            else
            {
                switch i % 3
                {
                case 0:  sum = sum * #wrap constant
                case 1:  sum ^= constant
                default: sum = sum + #wrap constant
                }
            }

            break
        }

        sum = sum * #wrap 33 + #wrap stored
    }

    return sum
}

private func countTables(module: *const IrModule)->u64
{
    let body = bodyOf(module)
    var count = 0_u64
    for table in body.tables where table.entryCount != 0
    {
        count += 1
    }

    return count
}

// Every value near the tests, wherever they are among the numbers of the type.
#test
{
    #[Swag.CallingConvention(.C)]
    alias Function = func(*const u64, u64)->u64

    const Types: [4] IrType = [.I8, .I16, .I32, .I64]
    for shape in SwitchShape
    {
        for type in Types
        {
            let mask   = X64.zeroExtend(type, Swag.U64.Max)
            let starts = [0_u64, 3, mask - 4, mask >> 1, (mask >> 1) - 5, mask & 0x1234_5678_9ABC_DEF0]
            for start in starts
            {
                // The tests are not in order, and the second one hides a part of the third one.
                var ranges: [TestCount] CaseRange
                let count = shape == .Few ? 2_u32 : TestCount
                for i in count
                {
                    let place = (i * 4 + 1) % count
                    let size  = shape == .Ranges and i % 3 == 0 ? 4_u32 : 1
                    let step  = shape == .Sparse ? 25_u64 : shape == .Spread ? 11 : shape == .Masked ? 3 : 2
                    ranges[i] = {(start + #wrap place * step) & mask, size}
                }

                var numbers: [512] u64
                for i in cast(u32, numbers.count)
                {
                    // What is above the type must not matter.
                    let isNear = i % 4 != 3
                    let number = isNear ? start + #wrap (i * 7 % 110) - #wrap 8 : cast(u64, i) * #wrap 0x9E37_79B9_7F4A_7C15
                    numbers[i] = number
                }

                let tests = ranges[0 until count]
                for isOptimized in [false, true]
                {
                    var module: IrModule
                    addSwitch(ref module, type, shape, tests)
                    if isOptimized
                    {
                        optimizeModule(ref module)
                    }

                    if isOptimized and shape != .Written and shape != .Storing
                    {
                        // No instruction compares with a constant of more than 32 bits.
                        let isShort = type != .I64 or X64.fits32(cast #bit(s64, start))
                        Swag.require((countTables(ref module) != 0) == (shape < FirstKept and isShort))
                    }

                    let program  = expect JitProgram.compile(ref module)
                    var function: Function
                    #[Swag.Trusted("addSwitch emits switch with the Function signature and C calling convention")]
                    {
                        function = cast(Function, program.address(0))
                    }

                    for i in numbers.count
                    {
                        Swag.require(function(ref numbers[i], 1) == follow(type, shape, tests, numbers[i until i + 1]))
                    }

                    Swag.require(function(ref numbers, numbers.count) == follow(type, shape, tests, numbers))
                }
            }
        }
    }
}

// One of the values can lead back to the first test, which then reads another integer.
#test
{
    #[Swag.CallingConvention(.C)]
    alias Function = func(*const u64)->u64

    const Skipped   = 6_u64
    const CaseCount = 5_u64
    for isOptimized in [false, true]
    {
        var module: IrModule
        var b     = IrWriter.start(ref module, "skip", .I64, [.I64])
        let loop  = b.addBlock()
        let place = b.value(.I64)
        b.copy(place, 0)
        b.jump(loop)
        b.begin(loop)
        let number = b.op(.Load, .I64, place)
        b.copy(place, b.op(.Add, .I64, place, b.integer(.I64, 8)))
        for i in CaseCount + 1
        {
            let isLast = i == CaseCount
            let own    = isLast ? loop : b.addBlock()
            let other  = b.addBlock()
            b.branch(b.op(.Eq, .I64, number, b.integer(.I64, cast(s64, isLast ? Skipped : i))), own, other)
            if not isLast
            {
                b.begin(own)
                b.ret(b.op(.Mul, .I64, place, b.integer(.I64, cast(s64, i * 7 + 3))))
            }

            b.begin(other)
        }

        b.ret(place)
        Swag.require(verifyModule(ref module).isValid())
        if isOptimized
        {
            optimizeModule(ref module)
        }

        Swag.require(countTables(ref module) == 1)
        let program  = expect JitProgram.compile(ref module)
        var function: Function
        #[Swag.Trusted("IrWriter emits skip with the Function signature and C calling convention")]
        {
            function = cast(Function, program.address(0))
        }

        for last in 12_u64 where last != Skipped
        {
            for skips in 4_u64
            {
                var numbers: [4] u64 = [Skipped, Skipped, Skipped, Skipped]
                numbers[skips] = last
                let end = cast(u64, ref numbers[skips]) + 8
                Swag.require(function(ref numbers[0]) == (last < CaseCount ? end * #wrap (last * 7 + 3) : end))
            }
        }
    }
}

// The start leads to the middle of the tests, whose end has a table of its own. The loop goes through all of them.
#test
{
    #[Swag.CallingConvention(.C)]
    alias Function = func(*const u64, u64)->u64

    const CaseCount = 10_u32
    for type in [IrType.I8, .I32, .I64]
    {
        for before in [1_u32, 2, 3, 5]
        {
            for isShared in [false, true]
            {
                var module: IrModule
                var b       = IrWriter.start(ref module, "loop", .I64, [.I64, .I64])
                let loop    = b.addBlock()
                let next    = b.addBlock()
                let more    = b.addBlock()
                let done    = b.addBlock()
                let place   = b.value(.I64)
                let sum     = b.value(.I64)
                let integer = b.value(type)
                var tests:  [CaseCount + 1] u32
                for i in tests.count
                {
                    tests[i] = b.addBlock()
                }

                // The number of elements tells whether the first tests are useful.
                b.copy(place, 0)
                b.copy(sum, b.integer(.I64, 1))
                b.copy(integer, b.op(.Load, type, place))
                let isSmall = b.op(.LtU, type, integer, b.integer(type, before))
                b.branch(isSmall, loop, isShared ? tests[before] : loop)

                b.begin(loop)
                b.copy(integer, b.op(.Load, type, place))
                b.jump(tests[0])
                for i in CaseCount
                {
                    let own = b.addBlock()
                    b.begin(tests[i])
                    b.branch(b.op(.Eq, type, integer, b.integer(type, i)), own, tests[i + 1])
                    b.begin(own)
                    b.copy(sum, b.op(i & 1 ? .Mul : .Add, .I64, sum, b.integer(.I64, cast(s64, i) * 4 + 3)))
                    b.jump(next)
                }

                b.begin(tests[CaseCount])
                b.copy(sum, b.op(.Xor, .I64, sum, b.integer(.I64, 0x5555)))
                b.jump(next)

                b.begin(next)
                b.copy(sum, b.op(.Mul, .I64, sum, b.integer(.I64, 33)))
                b.copy(place, b.op(.Add, .I64, place, b.integer(.I64, 8)))
                b.copy(1, b.op(.Sub, .I64, 1, b.integer(.I64, 1)))
                b.branch(b.op(.Eq, .I64, 1, b.integer(.I64, 0)), done, more)
                b.begin(more)
                b.jump(loop)
                b.begin(done)
                b.ret(sum)
                Swag.require(verifyModule(ref module).isValid())

                // A single test before the other table stays.
                Swag.require(countTables(ref module) == (isShared and before > 1 ? 2 : 1))
                let body = bodyOf(ref module)
                let table  = body.tables.back()
                let isFull = not isShared or before > 1
                Swag.require(table.first == (isFull ? 0 : before) and table.entryCount == CaseCount - (isFull ? 0 : before), Format.toString("% % % %", before, isShared, table.first, table.entryCount).toString())

                let program  = expect JitProgram.compile(ref module)
                var function: Function
                #[Swag.Trusted("IrWriter emits loop with the Function signature and C calling convention")]
                {
                    function = cast(Function, program.address(0))
                }

                let mask     = X64.zeroExtend(type, Swag.U64.Max)
                for start in 40_u64
                {
                    var numbers: [8] u64
                    var wanted = 1_u64
                    for i in cast(u32, numbers.count)
                    {
                        let number = (start * #wrap 7 + #wrap i * #wrap 5) % 13
                        numbers[i] = number == 12 ? mask : number == 11 ? mask / 2 + 1 : number
                        wanted     = numbers[i] >= CaseCount ? wanted ^ 0x5555 : numbers[i] & 1 ? wanted * #wrap (numbers[i] * 4 + 3) : wanted + #wrap (numbers[i] * 4 + 3)
                        wanted     = wanted * #wrap 33
                    }

                    Swag.require(function(ref numbers[0], numbers.count) == wanted)
                }
            }
        }
    }
}

// Short ladders of wide contiguous ranges keep direct branches. Dense cases still get a table.
#test
{
    for width in [1_u32, 4, 8]
    {
        var ranges: [5] CaseRange
        for ref range, i in ranges
        {
            deref range = {i * width, width}
        }

        var module: IrModule
        addSwitch(ref module, .I64, .Ranges, ranges)
        optimizeModule(ref module)
        Swag.require(countTables(ref module) == (width == 1 ? 1 : 0), Format.toString("case width %", width).toString())
    }
}

// A comparison reached from the default of a dense switch must
// establish its own flags even if its other predecessor just compared.
#test
{
    #[Swag.CallingConvention(.C)]
    alias Function = func(u64, u64, u64)->u64
    var module: IrModule
    var b        = IrWriter.start(ref module, "defaultFlags", .I64, [.I64, .I64, .I64])
    let previous = b.addBlock()
    let common   = b.addBlock()
    let less     = b.addBlock()
    let equal    = b.addBlock()
    let above    = b.addBlock()
    let table    = b.addBlock()
    b.branch(b.op(.Eq, .I64, 0, b.integer(.I64, 0)), previous, table)
    b.begin(previous)
    b.branch(b.op(.LtU, .I64, 1, b.integer(.I64, 123)), less, common)
    b.begin(common)
    b.branch(b.op(.Eq, .I64, 1, b.integer(.I64, 123)), equal, above)
    b.begin(less)
    b.ret(b.integer(.I64, 11))
    b.begin(equal)
    b.ret(b.integer(.I64, 12))
    b.begin(above)
    b.ret(b.integer(.I64, 13))
    b.begin(table)
    for i in TestCount
    {
        let own  = b.addBlock()
        let next = i + 1 == TestCount ? common : b.addBlock()
        b.branch(b.op(.Eq, .I64, 2, b.integer(.I64, i)), own, next)
        b.begin(own)
        b.ret(b.integer(.I64, i))
        if next != common
        {
            b.begin(next)
        }
    }

    Swag.require(countTables(ref module) == 1)
    let program = expect JitProgram.compile(ref module)
    var f: Function
    #[Swag.Trusted("IrWriter emits defaultFlags with the Function signature and C calling convention")]
    {
        f = cast(Function, program.address(0))
    }

    Swag.require(f(0, 122, 0) == 11)
    Swag.require(f(0, 123, 0) == 12)
    for i in TestCount
    {
        Swag.require(f(1, 123, i) == i)
    }

    Swag.require(f(1, 123, 100) == 12)
    Swag.require(f(1, 124, TestCount) == 13)
}
