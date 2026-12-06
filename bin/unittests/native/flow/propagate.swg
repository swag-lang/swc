#global private

// In a '#[Swag.Propagate]' function every unmarked fallible call reads as 'try': its failure
// goes to the nearest handler, which is the function's own 'fail' exit or an enclosing
// error-handling block. Calls that spell 'catch', 'expect', or 'assume' keep their handling.

struct PropagateError
{
    using base: Swag.BaseError
    code:       s32 = 0
}

func propagateCount(ok: bool, code = 1)->s32 fail
{
    if not ok
    {
        fail PropagateError{base: Swag.BaseError{"propagate"}, code: code}
    }
    return 10
}

func propagateErrorCode(err: maybe any)->s32
{
    if err is PropagateError as error
    {
        return error.code
    }
    return 0
}

#[Swag.Propagate]
func propagateSum(first, second: bool)->s32 fail
{
    let a = propagateCount(first, 1)
    let b = propagateCount(second, 2)
    return a + b
}

#test
{
    var errOutcome: Swag.Error
    var sum:        #decltype(expect propagateSum(true, true))
    catch { sum = try propagateSum(true, true) } into errOutcome
    let err = errOutcome.value()
    Swag.require(sum == 20 and err == null)
    var secondOutcome: Swag.Error
    discard catch propagateSum(true, false) into secondOutcome
    let second = secondOutcome.value()
    Swag.require(propagateErrorCode(second) == 2)
    var firstOutcome: Swag.Error
    discard catch propagateSum(false, true) into firstOutcome
    let first = firstOutcome.value()
    Swag.require(propagateErrorCode(first) == 1)
}

// A spelled 'catch' handles its own failure; the unmarked call after it still propagates.
#[Swag.Propagate]
func propagateAfterCatch(ok: bool)->s32 fail
{
    var errOutcome: Swag.Error
    let recovered = catch propagateCount(false, 3) into errOutcome orelse 0
    let err       = errOutcome.value()
    Swag.assert(recovered == 0 and propagateErrorCode(err) == 3)
    return propagateCount(ok, 4)
}

#test
{
    Swag.require((catch propagateAfterCatch(true) orelse 0) == 10)
    var errOutcome: Swag.Error
    discard catch propagateAfterCatch(false) into errOutcome
    let err = errOutcome.value()
    Swag.require(propagateErrorCode(err) == 4)
}

// Inside a 'catch' block, an unmarked call goes to that block, exactly where 'try' sends it.
#[Swag.Propagate]
func propagateIntoBlock(ok: bool)->s32 fail
{
    var reached = 0
    catch
    {
        discard propagateCount(ok, 5)
        reached = 1
    } as e { return -propagateErrorCode(e) }
    return reached + propagateCount(true)
}

#test
{
    Swag.require((catch propagateIntoBlock(true) orelse 0) == 11)
    Swag.require((catch propagateIntoBlock(false) orelse 0) == -5)
}

struct PropagateReader
{
    fails: bool
}

impl PropagateReader
{
    #[Swag.Propagate]
    mtd read()->s32 fail => propagateCount(not .fails, 6)
}

// Methods, nested arguments, and dynamic casts are fallible expressions too.
#[Swag.Propagate]
func propagateNested(reader: *PropagateReader, boxed: any)->s32 fail
{
    let value = cast(s32, boxed)
    return propagateCount(reader.read() == 10, 7) + value
}

#test
{
    var reader: PropagateReader
    Swag.require((catch propagateNested(ref reader, 5_s32) orelse 0) == 15)

    var castErrorOutcome: Swag.Error
    discard catch propagateNested(ref reader, "text") into castErrorOutcome
    let castError = castErrorOutcome.value()
    Swag.require(castError != null and propagateErrorCode(castError) == 0)

    reader.fails = true
    var readErrorOutcome: Swag.Error
    discard catch propagateNested(ref reader, 5_s32) into readErrorOutcome
    let readError = readErrorOutcome.value()
    Swag.require(propagateErrorCode(readError) == 6)
}

// Deferred cleanup runs on an implicit propagation as it does on 'try'.
#[Swag.Propagate]
func propagateDefer(ok: bool, log: *s32) fail
{
    defer #fail deref log += 100
    defer deref log += 1
    discard propagateCount(ok)
}

#test
{
    var log = 0
    discard catch propagateDefer(true, ref log)
    Swag.require(log == 1)
    discard catch propagateDefer(false, ref log)
    Swag.require(log == 102)
}

// An explicit inline expansion keeps the callee's propagation, whatever the caller spells.
#[Swag.Propagate, Swag.Inline]
func propagateInline(ok: bool)->s32 fail => propagateCount(ok, 8) + 1

#[Swag.Propagate]
func propagateGeneric!{T}(value: T, ok: bool)->T fail
{
    discard propagateCount(ok, 9)
    return value
}

#test
{
    Swag.require((catch propagateInline(true) orelse 0) == 11)
    var inlineErrorOutcome: Swag.Error
    discard catch propagateInline(false) into inlineErrorOutcome
    let inlineError = inlineErrorOutcome.value()
    Swag.require(propagateErrorCode(inlineError) == 8)

    Swag.require((catch propagateGeneric(3_s32, true) orelse 0) == 3)
    var genericErrorOutcome: Swag.Error
    discard catch propagateGeneric(1.5_f32, false) into genericErrorOutcome
    let genericError = genericErrorOutcome.value()
    Swag.require(propagateErrorCode(genericError) == 9)
}

// An attribute block broadcasts 'Swag.Propagate' to each function it holds.
#[Swag.Propagate]
{
    func propagateBlockFirst(ok: bool)->s32 fail  => propagateCount(ok, 10)
    func propagateBlockSecond(ok: bool)->s32 fail => propagateBlockFirst(ok) * 2
}

#test
{
    Swag.require((catch propagateBlockSecond(true) orelse 0) == 20)
    var errOutcome: Swag.Error
    discard catch propagateBlockSecond(false) into errOutcome
    let err = errOutcome.value()
    Swag.require(propagateErrorCode(err) == 10)
}
