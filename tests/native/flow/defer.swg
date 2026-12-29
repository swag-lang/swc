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

func deferValue()->s64
{
    return 6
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

func deferFunctionReturnTrace()->DeferReturnInfo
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

func deferWhileReturnTrace()->DeferReturnInfo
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

func deferBlockBodyTrace()->DeferReturnInfo
{
    with var result: #returntype
    {
        .value = 666
        .trace = 0
    }

    defer
    {
        DeferTrace = deferValue()
    }

    return result
}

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
        defer appendDeferTrace(5)
        appendDeferTrace(6)
    }

    return DeferTrace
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

func deferReturnDropInfo()->DeferDropInfo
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

#[Swag.Warning("sema_warn_unreachable_code", .Disable)]
func deferEarlyReturnBeforeRegistration()->s64
{
    resetDeferTrace()
    appendDeferTrace(1)
    return DeferTrace
    defer appendDeferTrace(2)
}

func deferFailTrace()->s64
{
    resetDeferTrace()
    catch deferFailTop()
    return DeferTrace
}

func deferConditionalReturnTrace()->DeferReturnInfo fail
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

func deferConditionalFailImpl() fail
{
    resetDeferTrace()
    defer #fail appendDeferTrace(1)
    defer #nofail appendDeferTrace(2)
    appendDeferTrace(3)
    fail ErrDefer{}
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
        catch deferFailTop()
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
        catch deferFailTop()
    }

    return DeferTrace
}

func deferNoErrAfterCaughtFailureTrace()->s64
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

    resetDeferTrace()
    catch failWithErrDefer()
    catch succeedWithNoErrDefer()
    return DeferTrace
}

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

#test
{
    Swag.require(deferScopeOrder() == 42315)
}

#test
{
    let v = deferFunctionReturnTrace()
    Swag.require(v.value == 42)
    Swag.require(DeferTrace == 19)
}

#test
{
    Swag.require(deferIfBranch(true) == 215)
    Swag.require(deferIfBranch(false) == 435)
}

#test
{
    Swag.require(deferIfSingleStmtExecutesImmediately(true) == 12)
    Swag.require(deferIfSingleStmtExecutesImmediately(false) == 2)
}

#test
{
    Swag.require(deferNoErrAfterCaughtFailureTrace() == 3165)
}

#test
{
    Swag.require(deferWhileControl() == 9123)
}

#test
{
    let v = deferWhileReturnTrace()
    Swag.require(v.value == 42)
    Swag.require(DeferTrace == 172)
}

#test
{
    resetDeferTrace()
    let v = deferBlockBodyTrace()
    Swag.require(v.value == 666)
    Swag.require(DeferTrace == 6)
}

#test
{
    Swag.require(deferNestedLoopControl() == 10)
}

#test
{
    Swag.require(deferForCStyle() == 8123)
}

#test
{
    Swag.require(deferForRange() == 6123)
}

#test
{
    Swag.require(deferForeach() == 7123)
}

#test
{
    Swag.require(deferSwitch(1) == 8192)
    Swag.require(deferSwitch(2) == 92)
    Swag.require(deferSwitch(3) == 43)
    Swag.require(deferSwitch(9) == 65)
}

#test
{
    let v = deferBreakToScopeAndDrop()
    Swag.require(v.count == 2)
    Swag.require(v.drops == 2)
}

#test
{
    let v = deferParameterDropInfo()
    Swag.require(v.count == 0)
    Swag.require(v.drops == 1)
}

#test
{
    let v = deferEmbeddedParameterDropInfo()
    Swag.require(v.count == 0)
    Swag.require(v.drops == 1)
}

#test
{
    let v = deferReturnDropInfo()
    Swag.require(v.count == 42)
    Swag.require(DropCount == 1)
}

#test
{
    Swag.require(deferBreakToScope() == 213)
}

#test
{
    let v = catch deferConditionalReturnTrace() orelse DeferReturnInfo{}
    Swag.require(v.value == 7)
    Swag.require(DeferTrace == 32)
}

#test
{
    Swag.require(deferConditionalFailTrace() == 31)
    // Both statement catches handle the failure before the block exits and run its '#nofail' defer.
    Swag.require(deferConditionalCatchTrace() == 1242)
    Swag.require(deferConditionalCatchElseTrace() == 1242)
}

#test
{
    var a = 0
    scope
    {
        defer a = 2
        a = 3
    }
    Swag.require(a == 2)
}

#[Swag.Mixin]
func scopeLock()
{
    var a = 4
    defer G = a
}

var G = 0

#test
{
    scope
    {
        scopeLock()
        Swag.require(a == 4)
        defer a += 1
    }

    Swag.require(G == 5)
}

#test
{
    Swag.require(deferStackAddressAfterSkippedBranch() == cast(*u8, 0x1234_u64))
}
