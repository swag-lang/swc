#global private

var DeferTrace: s64 = 0

func resetDeferTrace()
{
    DeferTrace = 0
}

func appendDeferTrace(value: s64)
{
    DeferTrace = DeferTrace * 10 + value
}

struct DeferReturnInfo
{
    value: s32
    trace: s64
}

struct DeferDropTracker
{
    value: s32 = 0
}

var DropCount: u32 = 0

impl DeferDropTracker
{
    mtd opDrop()
    {
        DropCount += 1
    }
}

struct DeferDropHolder
{
    inner: DeferDropTracker
}

struct DeferDropInfo
{
    count: s32
    drops: u32
}

func deferBreakToScopeAndDrop()->DeferDropInfo
{
    DropCount = 0
    with var result: #returntype
    {
        .count = 0
        .drops = 0
    }

    scope(Outer)
    {
        var x: DeferDropTracker
        defer result.count += 1
        for _ in 1
        {
            var y: DeferDropTracker
            defer result.count += 1
            break to Outer
        }
    }

    result.drops = DropCount
    return result
}

#[Swag.NoInline]
func consumeDropTracker(_: DeferDropTracker) {}

#[Swag.NoInline]
func consumeDropHolder(_: DeferDropHolder) {}

#[Swag.NoInline]
func deferSkippedAddressBranch()->bool
{
    return false
}

#[Swag.NoInline]
func consumePointerForDefer(_: *u8) {}

func deferParameterDropInfo()->DeferDropInfo
{
    DropCount = 0
    with var result: #returntype
    {
        .count = 0
        .drops = 0
    }

    scope
    {
        var x: DeferDropTracker
        consumeDropTracker(x)
        result.count = cast(s32, DropCount)
    }

    result.drops = DropCount
    return result
}

func deferEmbeddedParameterDropInfo()->DeferDropInfo
{
    DropCount = 0
    with var result: #returntype
    {
        .count = 0
        .drops = 0
    }

    scope
    {
        var x: DeferDropHolder
        consumeDropHolder(x)
        result.count = cast(s32, DropCount)
    }

    result.drops = DropCount
    return result
}

func deferReturnDropInfoBody()->DeferDropInfo
{
    DropCount = 0
    with var result: #returntype
    {
        .count = 42
        .drops = 0
    }

    var x: DeferDropTracker
    x.value = 1
    return result
}

// Defers and drops run when the body returns: read their counters afterwards.
func deferReturnDropInfo()->DeferDropInfo
{
    var result = deferReturnDropInfoBody()
    result.drops = DropCount
    return result
}

#test
{
    func deferBlockBodyTraceBody()->DeferReturnInfo
    {
        with var result: #returntype
        {
            .value = 666
            .trace = 0
        }

        defer
        {
            DeferTrace = 6
        }

        return result
    }

    // The defer runs when the body returns: read what it wrote afterwards.
    func deferBlockBodyTrace()->DeferReturnInfo
    {
        resetDeferTrace()
        var result = deferBlockBodyTraceBody()
        result.trace = DeferTrace
        return result
    }

    const V = #run deferBlockBodyTrace()
    #assert(V.value == 666)
    #assert(V.trace == 6)
}

#test
{
    func deferScopeOrder()->s64
    {
        resetDeferTrace()
        scope
        {
            defer appendDeferTrace(1)
            defer
            {
                appendDeferTrace(2)
                appendDeferTrace(3)
            }

            appendDeferTrace(4)
        }

        appendDeferTrace(5)
        return DeferTrace
    }

    const V = #run deferScopeOrder()
    #assert(V == 42315)
}

#test
{
    func deferFunctionReturnTraceBody()->DeferReturnInfo
    {
        resetDeferTrace()
        with var result: #returntype
        {
            .value = 42
            .trace = -1
        }

        defer appendDeferTrace(9)
        appendDeferTrace(1)
        return result
    }

    // Defers and drops run when the body returns: read their counters afterwards.
    func deferFunctionReturnTrace()->DeferReturnInfo
    {
        var result = deferFunctionReturnTraceBody()
        result.trace = DeferTrace
        return result
    }

    const V = #run deferFunctionReturnTrace()
    #assert(V.value == 42)
    #assert(V.trace == 19)
}

#test
{
    func deferIfBranch(takeIf: bool)->s64
    {
        resetDeferTrace()
        if takeIf
        {
            defer appendDeferTrace(1)
            appendDeferTrace(2)
        }
        else
        {
            defer appendDeferTrace(3)
            appendDeferTrace(4)
        }

        appendDeferTrace(5)
        return DeferTrace
    }

    const V0 = #run deferIfBranch(true)
    const V1 = #run deferIfBranch(false)
    #assert(V0 == 215)
    #assert(V1 == 435)
}

#test
{
    func deferIfSingleStmtExecutesImmediately(takeIf: bool)->s64
    {
        resetDeferTrace()
        if takeIf
        {
            defer appendDeferTrace(1)
        }

        appendDeferTrace(2)
        return DeferTrace
    }

    const V0 = #run deferIfSingleStmtExecutesImmediately(true)
    const V1 = #run deferIfSingleStmtExecutesImmediately(false)
    #assert(V0 == 12)
    #assert(V1 == 2)
}

#test
{
    func deferWhileControl()->s64
    {
        resetDeferTrace()
        var i: s32 = 0

        while i < 4
        {
            i += 1
            defer appendDeferTrace(cast(s64, i))

            if i == 2
            {
                continue
            }
            if i == 3
            {
                break
            }

            appendDeferTrace(9)
        }

        return DeferTrace
    }

    const V = #run deferWhileControl()
    #assert(V == 9123)
}

#test
{
    func deferWhileReturnTraceBody()->DeferReturnInfo
    {
        resetDeferTrace()
        with var result: #returntype
        {
            .value = -1
            .trace = -1
        }

        var i: s32 = 0

        while i < 4
        {
            i += 1
            defer appendDeferTrace(cast(s64, i))

            if i == 2
            {
                result.value = 42
                appendDeferTrace(7)
                return result
            }
        }

        return result
    }

    // Defers and drops run when the body returns: read their counters afterwards.
    func deferWhileReturnTrace()->DeferReturnInfo
    {
        var result = deferWhileReturnTraceBody()
        result.trace = DeferTrace
        return result
    }

    const V = #run deferWhileReturnTrace()
    #assert(V.value == 42)
    #assert(V.trace == 172)
}

#test
{
    // compiler855
    func deferNestedLoopControl()->s32
    {
        var count = 0
        for _ in 10
        {
            defer count -= 1
            scope
            {
                defer count += 2
                continue
            }
        }

        return count
    }

    const V = #run deferNestedLoopControl()
    #assert(V == 10)
}

#test
{
    func deferForCStyle()->s64
    {
        resetDeferTrace()
        for var i = 0; i < 4; i += 1
        {
            defer appendDeferTrace(cast(s64, i) + 1)

            if i == 1
            {
                continue
            }
            if i == 2
            {
                break
            }

            appendDeferTrace(8)
        }

        return DeferTrace
    }

    const V = #run deferForCStyle()
    #assert(V == 8123)
}

#test
{
    func deferForRange()->s64
    {
        resetDeferTrace()
        for i in 1 to 4
        {
            defer appendDeferTrace(cast(s64, i))

            if i == 2
            {
                continue
            }
            if i == 3
            {
                break
            }

            appendDeferTrace(6)
        }

        return DeferTrace
    }

    const V = #run deferForRange()
    #assert(V == 6123)
}

#test
{
    func deferForeach()->s64
    {
        resetDeferTrace()
        var arr: [4] s32 = [1, 2, 3, 4]

        for v in arr
        {
            defer appendDeferTrace(cast(s64, v))

            if v == 2
            {
                continue
            }
            if v == 3
            {
                break
            }

            appendDeferTrace(7)
        }

        return DeferTrace
    }

    const V = #run deferForeach()
    #assert(V == 7123)
}

#test
{
    // compiler1312, compiler1313, compiler1314
    let v0 = deferBreakToScopeAndDrop()
    let v1 = deferParameterDropInfo()
    let v2 = deferReturnDropInfo()
    let v3 = deferEmbeddedParameterDropInfo()
    Swag.require(v0.count == 2)
    Swag.require(v0.drops == 2)
    Swag.require(v1.count == 0)
    Swag.require(v1.drops == 1)
    Swag.require(v2.count == 42)
    Swag.require(v2.drops == 1)
    Swag.require(v3.count == 0)
    Swag.require(v3.drops == 1)
}

#test
{
    func deferSwitch(v: s32)->s64
    {
        resetDeferTrace()
        switch v
        {
        case 1:
            defer appendDeferTrace(1)
            appendDeferTrace(8)
            fallthrough

        case 2:
            defer appendDeferTrace(2)
            appendDeferTrace(9)
            break

        case 3:
            defer appendDeferTrace(3)
            appendDeferTrace(4)
            break

        default:
            appendDeferTrace(5)
        }

        return DeferTrace
    }

    const V0 = #run deferSwitch(1)
    const V1 = #run deferSwitch(2)
    const V2 = #run deferSwitch(3)
    const V3 = #run deferSwitch(9)
    #assert(V0 == 8192)
    #assert(V1 == 92)
    #assert(V2 == 43)
    #assert(V3 == 5)
}

#test
{
    // compiler2346
    #[Swag.Warning("sema_warn_unreachable_code", .Disable)]
    func deferEarlyReturnBeforeRegistration()->s64
    {
        resetDeferTrace()
        appendDeferTrace(1)
        return DeferTrace
        defer appendDeferTrace(2)
    }

    const V = #run deferEarlyReturnBeforeRegistration()
    #assert(V == 1)
}

#test
{
    // compiler2735, compiler2736
    struct ErrDefer {}

    #[Swag.Inline]
    func deferFailLeaf() fail
    {
        defer appendDeferTrace(1)
        fail ErrDefer{}
    }

    #[Swag.Inline]
    func deferFailMid() fail
    {
        defer appendDeferTrace(2)
        try deferFailLeaf()
    }

    #[Swag.Inline]
    func deferFailTop() fail
    {
        defer appendDeferTrace(4)
        try deferFailMid()
    }

    func deferFailTrace()->s64
    {
        resetDeferTrace()
        catch deferFailTop()
        return DeferTrace
    }

    const V = #run deferFailTrace()
    #assert(V == 124)
}

#test
{
    struct ErrConditional {}

    func deferConditionalReturnTraceBody()->DeferReturnInfo fail
    {
        resetDeferTrace()
        with var result: #returntype
        {
            .value = 7
            .trace = -1
        }

        defer #fail appendDeferTrace(1)
        defer #nofail appendDeferTrace(2)
        appendDeferTrace(3)
        return result
    }

    // Defers and drops run when the body returns: read their counters afterwards.
    func deferConditionalReturnTrace()->DeferReturnInfo fail
    {
        var result = try deferConditionalReturnTraceBody()
        result.trace = DeferTrace
        return result
    }

    func deferConditionalFailImpl() fail
    {
        resetDeferTrace()
        defer #fail appendDeferTrace(1)
        defer #nofail appendDeferTrace(2)
        appendDeferTrace(3)
        fail ErrConditional{}
    }

    func deferConditionalFailTrace()->s64
    {
        catch deferConditionalFailImpl()
        return DeferTrace
    }

    func deferConditionalCatchTrace()->s64
    {
        resetDeferTrace()
        scope
        {
            defer #fail appendDeferTrace(1)
            defer #nofail appendDeferTrace(2)
            catch deferConditionalFailImpl()
        }

        return DeferTrace
    }

    func deferConditionalCatchElseTrace()->s64
    {
        resetDeferTrace()
        scope
        {
            defer #fail appendDeferTrace(1)
            defer #nofail appendDeferTrace(2)
            catch deferConditionalFailImpl()
        }

        return DeferTrace
    }

    const returnInfo = #run catch deferConditionalReturnTrace() orelse DeferReturnInfo{}
    const failTrace  = #run deferConditionalFailTrace()
    const catchTrace = #run deferConditionalCatchTrace()
    const tryTrace   = #run deferConditionalCatchElseTrace()
    #assert(returnInfo.value == 7)
    #assert(returnInfo.trace == 32)
    #assert(failTrace == 31)
    // Both statement catches handle the failure before the block exits and run its '#nofail' defer.
    #assert(catchTrace == 312)
    #assert(tryTrace == 312)
}

#test
{
    func deferBreakToScope()->s64
    {
        resetDeferTrace()
        scope(Outer)
        {
            defer appendDeferTrace(1)
            scope
            {
                defer appendDeferTrace(2)
                break to Outer
            }

            appendDeferTrace(9)
        }

        appendDeferTrace(3)
        return DeferTrace
    }

    const V = #run deferBreakToScope()
    #assert(V == 213)
}

#test
{
    struct ErrSticky {}

    func failWithErrDefer() fail
    {
        defer #fail appendDeferTrace(1)
        defer #nofail appendDeferTrace(2)
        appendDeferTrace(3)
        fail ErrSticky{}
    }

    func succeedWithNoErrDefer() fail
    {
        defer #fail appendDeferTrace(4)
        defer #nofail appendDeferTrace(5)
        appendDeferTrace(6)
    }

    func deferNoErrAfterCaughtFailureTrace()->s64
    {
        resetDeferTrace()
        catch failWithErrDefer()
        catch succeedWithNoErrDefer()
        return DeferTrace
    }

    const V = #run deferNoErrAfterCaughtFailureTrace()
    #assert(V == 3165)
}

#test
{
    func deferStackAddressAfterSkippedBranch()->*u8
    {
        var value = cast(*u8, 0x1234_u64)
        defer
        {
            if deferSkippedAddressBranch()
            {
                consumePointerForDefer(value)
            }
            Swag.assert(value == cast(*u8, 0x1234_u64))
        }

        return value
    }

    const V = #run deferStackAddressAfterSkippedBranch()
    #assert(V == cast(*u8, 0x1234_u64))
}
