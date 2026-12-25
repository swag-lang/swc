#global private

// Advent of Code 2024 Day 7: determine which calibration equations can be
// satisfied by inserting operators, using heap-allocated equation storage
// and explicit cleanup through defer.

const InitialEquationCapacity = 4_u32
const MaxOperands = 16_u32

const SampleInput =
    """
        190: 10 19
        3267: 81 40 27
        83: 17 5
        156: 15 6
        7290: 6 8 6 15
        161011: 16 10 13
        192: 17 8 14
        21037: 9 7 18 13
        292: 11 6 16 20
        """

const SingleInput = "6: 2 3\n"
const ConcatInput = "156: 15 6\n192: 17 8 14\n"

enum Operator: u8
{
    Add
    Mul
    Concat
}

struct Equation
{
    target:       u64
    operandCount: u32
    operands:     [MaxOperands] u64
}

struct EquationList
{
    data:      maybe [*] Equation
    count:     u32
    capacity:  u32
    growCount: u32
}

struct CalibrationReport
{
    equationCount:  u32
    twoOpTotal:     u64
    threeOpTotal:   u64
    allocGrowCount: u32
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

func isDigit(ch: u8)->bool
{
    return ch >= '0' and ch <= '9'
}

func isLineBreak(ch: u8)->bool
{
    return ch == '\n'_u8 or ch == '\r'_u8
}

func concatNumbers(a, b: u64)->u64
{
    var magnitude = 1_u64
    var tmp       = b
    for
    {
        magnitude *= 10
        tmp       /= 10
        if tmp == 0
        {
            break
        }
    }

    return a * magnitude + b
}

// ---------------------------------------------------------------------------
// Heap-allocated equation list
// ---------------------------------------------------------------------------

func initEquationList(initialCapacity: u32)->EquationList
{
    var result: EquationList
    result.capacity = initialCapacity
    result.data     = cast(maybe [*] Equation, testAlloc(cast(u64, initialCapacity) * cast(u64, #sizeof(Equation))))
    Swag.assert(result.data != null)
    return result
}

func freeEquationList(list: EquationList)
{
    if list.data
    {
        testFree(list.data)
    }
}

func appendEquation(list: EquationList, eq: Equation)->EquationList
{
    var result = list

    if result.count == result.capacity
    {
        let newCapacity = result.capacity * 2_u32
        result.data = cast(maybe [*] Equation, testRealloc(result.data, cast(u64, newCapacity) * cast(u64, #sizeof(Equation))))
        Swag.assert(result.data != null)
        result.capacity  = newCapacity
        result.growCount += 1_u32
    }

    let data = unwrap result.data
    data[result.count] = eq
    result.count       += 1_u32
    return result
}

// ---------------------------------------------------------------------------
// Parsing
// ---------------------------------------------------------------------------

func parseU64(bytes: [..] const u8, pos: *u32)->u64
{
    var value: u64
    while deref pos < bytes.count and isDigit(bytes[deref pos])
    {
        value     = value * 10 + cast(u64, (bytes[deref pos] - '0'))
        deref pos += 1
    }

    return value
}

func skipSpaces(bytes: [..] const u8, pos: *u32)
{
    while deref pos < bytes.count and bytes[deref pos] == ' '_u8
    {
        deref pos += 1
    }
}

func parseEquations(text: string)->EquationList
{
    let bytes = cast([..] const u8, text)
    var list  = initEquationList(InitialEquationCapacity)
    var pos: u32

    while pos < bytes.count
    {
        if isLineBreak(bytes[pos])
        {
            pos += 1
            continue
        }

        var eq: Equation
        eq.target = parseU64(bytes, ref pos)

        Swag.assert(pos < bytes.count and bytes[pos] == ':'_u8)
        pos += 1
        skipSpaces(bytes, ref pos)

        while pos < bytes.count and not isLineBreak(bytes[pos])
        {
            Swag.assert(eq.operandCount < MaxOperands)
            eq.operands[eq.operandCount] = parseU64(bytes, ref pos)
            eq.operandCount += 1
            skipSpaces(bytes, ref pos)
        }

        list = appendEquation(list, eq)
    }

    return list
}

// ---------------------------------------------------------------------------
// Solver: recursive operator search
// ---------------------------------------------------------------------------

func canSolve(eq: Equation, accumulator: u64, index: u32, allowConcat: bool)->bool
{
    if index == eq.operandCount
    {
        return accumulator == eq.target
    }
    if accumulator > eq.target
    {
        return false
    }

    let next      = eq.operands[index]
    let nextIndex = index + 1

    if canSolve(eq, accumulator + next, nextIndex, allowConcat)
    {
        return true
    }
    if canSolve(eq, accumulator * next, nextIndex, allowConcat)
    {
        return true
    }
    if allowConcat and canSolve(eq, concatNumbers(accumulator, next), nextIndex, allowConcat)
    {
        return true
    }

    return false
}

func isEquationSolvable(eq: Equation, allowConcat: bool)->bool
{
    if eq.operandCount == 0
    {
        return eq.target == 0
    }
    return canSolve(eq, eq.operands[0], 1, allowConcat)
}

// ---------------------------------------------------------------------------
// Report
// ---------------------------------------------------------------------------

func calibrate(text: string)->CalibrationReport
{
    var list = parseEquations(text)
    defer freeEquationList(list)

    var result: CalibrationReport
    result.equationCount  = list.count
    result.allocGrowCount = list.growCount

    let data = unwrap list.data
    for index in list.count
    {
        let eq = data[cast(u32, index)]

        if isEquationSolvable(eq, false)
        {
            result.twoOpTotal += eq.target
        }
        if isEquationSolvable(eq, true)
        {
            result.threeOpTotal += eq.target
        }
    }

    return result
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

#test
{
    Swag.require(concatNumbers(15, 6) == 156)
    Swag.require(concatNumbers(1, 0) == 10)
    Swag.require(concatNumbers(0, 5) == 5)
    Swag.require(concatNumbers(12, 345) == 12345)
    Swag.require(concatNumbers(99, 99) == 9999)
}

#test
{
    let sample = calibrate(SampleInput)

    Swag.require(sample.equationCount == 9_u32)
    Swag.require(sample.twoOpTotal == 3749_u64)
    Swag.require(sample.threeOpTotal == 11387_u64)
    Swag.require(sample.allocGrowCount == 2_u32)
}

#test
{
    let single = calibrate(SingleInput)

    Swag.require(single.equationCount == 1_u32)
    Swag.require(single.twoOpTotal == 6_u64)
    Swag.require(single.threeOpTotal == 6_u64)
    Swag.require(single.allocGrowCount == 0_u32)
}

#test
{
    let concat = calibrate(ConcatInput)

    Swag.require(concat.equationCount == 2_u32)
    Swag.require(concat.twoOpTotal == 0_u64)
    Swag.require(concat.threeOpTotal == 348_u64)
}
