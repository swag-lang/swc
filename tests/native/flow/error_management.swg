#global private

struct ErrValue
{
    using base: Swag.BaseError
    code:       s32 = 0
}

struct OtherErrValue
{
    using base: Swag.BaseError
    code:       s32 = 0
}

struct CatchInfo
{
    value:  s32
    hasErr: bool
    code:   s32
}

struct AggregateResult
{
    first:   s32 = 0
    second:  s32 = 0
    payload: [3] s32
}

struct AggregateInfo
{
    value:     AggregateResult
    hasErr:    bool
    code:      s32
    messageOk: bool
}

enum FailStrictEnum: u32
{
    Zero = 0,
    One  = 1
}

#[Swag.Strict]
alias FailStrictEnumAlias = FailStrictEnum

struct NullInfo
{
    isNull: bool
    hasErr: bool
    code:   s32
}

struct TraceInfo
{
    value:  s32
    hasErr: bool
    code:   s32
    trace:  s64
}

struct AggregateTraceInfo
{
    value:  AggregateResult
    hasErr: bool
    code:   s32
    trace:  s64
}

struct ErrCastInfo
{
    exactType:     bool
    baseType:      bool
    wrongType:     bool
    exactCastOk:   bool
    baseCastOk:    bool
    wrongCastNull: bool
    code:          s32
    messageOk:     bool
}

struct ErrNullCastInfo
{
    exactType:     bool
    baseType:      bool
    exactCastNull: bool
    baseCastNull:  bool
}

var ErrorTrace: s64 = 0

func resetErrorTrace()
{
    ErrorTrace = 0
}

func appendErrorTrace(value: s64)
{
    ErrorTrace = ErrorTrace * 10 + value
}

func mayFailValue(value: s32 = 42)->s32 fail
{
    return value
}

func mayFailVoid() fail {}

func tryIfElse(condition: bool) fail
{
    resetErrorTrace()
    if condition
    {
        try mayFailVoid()
    }
    else
    {
        appendErrorTrace(1)
    }
}

func alwaysFailValue(code: s32)->s32 fail
{
    fail ErrValue{code: code}
}

func alwaysFailVoid(code: s32) fail
{
    fail ErrValue{code: code}
}

func alwaysFailTypedVoid(code: s32) fail
{
    fail ErrValue{base: Swag.BaseError{"typed error"}, code: code}
}

func alwaysFailStrictEnum(code: s32)->FailStrictEnumAlias fail
{
    fail ErrValue{code: code}
}

func currentErrCode(err: maybe any)->s32
{
    if err == null
    {
        return 0
    }

    return assume cast (ErrValue, err).code
}

#[Swag.Inline]
func inlineMayFailValue(value: s32)->s32 fail
{
    return value
}

#[Swag.Inline]
func inlineAlwaysFailValue(code: s32)->s32 fail
{
    fail ErrValue{code: code}
}

func propagateExplicitSuccess()->s32 fail
{
    return try mayFailValue(42)
}

func propagateExplicitFailure()->s32 fail
{
    return try alwaysFailValue(17)
}

func propagateTrySuccess()->s32 fail
{
    return try mayFailValue(51)
}

func propagateTryFailure()->s32 fail
{
    return try alwaysFailValue(18)
}

func propagateTryVoidSuccess() fail
{
    try mayFailVoid()
}

func propagateExplicitVoidFailure() fail
{
    try alwaysFailVoid(19)
}

func propagateTryBlockVoidFailure() fail
{
    try
    {
        try alwaysFailVoid(21)
    }
}

func aggregateSuccess(seed: s32)->AggregateResult fail
{
    return AggregateResult{
        first: seed,
        second: seed + 1,
        payload: [seed + 2, seed + 3, seed + 4]
        }
}

func aggregateFailure(code: s32)->AggregateResult fail
{
    fail ErrValue{base: Swag.BaseError{"aggregate failure"}, code: code}
}

func nullablePointerFailure(code: s32)->maybe *s32 fail
{
    fail ErrValue{code: code}
}

func nullableStringFailure(code: s32)->maybe string fail
{
    fail ErrValue{code: code}
}

func nullableSliceFailure(code: s32)->maybe [..] s32 fail
{
    fail ErrValue{code: code}
}

func chainTryLeaf()->s32 fail
{
    defer appendErrorTrace(1)
    return try alwaysFailValue(81)
}

func chainTryMid()->s32 fail
{
    defer appendErrorTrace(2)
    return try chainTryLeaf()
}

func chainTryTop()->s32 fail
{
    defer appendErrorTrace(4)
    return try chainTryMid()
}

func deferFailAfterReturn()->s32 fail
{
    defer appendErrorTrace(3)
    defer
    {
        appendErrorTrace(2)
        fail ErrValue{code: 82}
    }

    appendErrorTrace(1)
    return 99
}

func errDeferOverrideFailure()->s32 fail
{
    defer appendErrorTrace(3)
    defer #fail
    {
        appendErrorTrace(2)
        fail ErrValue{code: 84}
    }

    appendErrorTrace(1)
    fail ErrValue{code: 83}
}

func aggregateDeferFail()->AggregateResult fail
{
    defer
    {
        appendErrorTrace(2)
        fail ErrValue{code: 85}
    }

    appendErrorTrace(1)
    return AggregateResult{
        first: 10,
        second: 11,
        payload: [12, 13, 14]
        }
}

func nestedTryHandled()->s32
{
    var errOutcome: Swag.Error
    catch {
        try alwaysFailVoid(23)
    } into errOutcome
    let err = errOutcome.value()

    if err == null
    {
        return -1
    }

    return assume cast (ErrValue, err).code
}

#[Swag.Inline]
func traceFailLeaf() fail
{
    defer appendErrorTrace(1)
    fail ErrValue{code: 31}
}

#[Swag.Inline]
func traceFailMid() fail
{
    defer appendErrorTrace(2)
    try traceFailLeaf()
}

#[Swag.Inline]
func traceFailTop() fail
{
    defer appendErrorTrace(4)
    try traceFailMid()
}

func traceFailCatch()->s64
{
    resetErrorTrace()
    catch traceFailTop()
    return ErrorTrace
}

func catchAggregateSuccess()->AggregateResult
{
    return catch aggregateSuccess(70) orelse AggregateResult{}
}

func inlineCatchFailureInfo()->CatchInfo
{
    var result:     CatchInfo
    var errOutcome: Swag.Error
    catch { result.value = try inlineAlwaysFailValue(41) } into errOutcome
    let err = errOutcome.value()
    result.hasErr = err != null
    if err != null
    {
        let ev = assume cast (ErrValue, err)
        result.code = ev.code
    }

    return result
}

func catchFailureInfo()->CatchInfo
{
    var result:      CatchInfo
    var err2Outcome: Swag.Error
    catch { result.value = try propagateExplicitFailure() } into err2Outcome
    let err2 = err2Outcome.value()
    result.hasErr = err2 != null
    if err2 != null
    {
        let ev = assume cast (ErrValue, err2)
        result.code = ev.code
    }

    return result
}

func catchAggregateFailureInfo()->AggregateInfo
{
    var result:      AggregateInfo
    var err3Outcome: Swag.Error
    catch { result.value = try aggregateFailure(71) } into err3Outcome
    let err3 = err3Outcome.value()
    result.hasErr = err3 != null
    if err3 != null
    {
        let ev = assume cast (ErrValue, err3)
        result.code      = ev.code
        result.messageOk = ev.message == "aggregate failure"
    }

    return result
}

func catchTryFailureInfo()->CatchInfo
{
    var result:      CatchInfo
    var err4Outcome: Swag.Error
    catch { result.value = try propagateTryFailure() } into err4Outcome
    let err4 = err4Outcome.value()
    result.hasErr = err4 != null
    if err4 != null
    {
        let ev = assume cast (ErrValue, err4)
        result.code = ev.code
    }

    return result
}

func catchStrictEnumFailureInfo()->bool
{
    var err5Outcome: Swag.Error
    let value = catch alwaysFailStrictEnum(87) into err5Outcome orelse cast(FailStrictEnumAlias, FailStrictEnum.Zero)
    let err5  = err5Outcome.value()
    return value == cast(FailStrictEnumAlias, FailStrictEnum.Zero) and
           err5 != null and
           currentErrCode(err5) == 87
}

func dismissAggregateSuccess()->AggregateResult
{
    return catch aggregateSuccess(80) orelse AggregateResult{}
}

func inlineDismissFailureInfo()->CatchInfo
{
    var result: CatchInfo
    // Keep the written fallback and release the error without a capture.
    result.value  = catch inlineAlwaysFailValue(42) orelse 0
    result.hasErr = false
    result.code   = 0
    return result
}

func dismissFailureInfo()->CatchInfo
{
    var result: CatchInfo
    // Keep the written fallback and release the error without a capture.
    result.value  = catch propagateExplicitFailure() orelse 0
    result.hasErr = false
    result.code   = 0
    return result
}

func dismissAggregateFailureInfo()->AggregateInfo
{
    var result: AggregateInfo
    // Keep the written fallback and release the error without a capture.
    result.value  = catch aggregateFailure(72) orelse AggregateResult{}
    result.hasErr = false
    result.code   = 0
    return result
}

func repeatedCatchFailureSum()->s32
{
    var result: s32 = 0
    for index in 40
    {
        var err6Outcome: Swag.Error
        catch alwaysFailVoid(cast(s32, index) + 1) into err6Outcome
        let err6 = err6Outcome.value()
        let err  = assume cast (ErrValue, err6)
        result += err.code
    }

    return result
}

func catchNullablePointerFailureInfo()->NullInfo
{
    var result:     NullInfo
    var errOutcome: Swag.Error
    var value:      maybe *s32
    catch { value = try nullablePointerFailure(73) } into errOutcome
    let err = errOutcome.value()
    result.isNull = value == null
    result.hasErr = err != null
    result.code   = currentErrCode(err)
    return result
}

func catchNullableStringFailureInfo()->NullInfo
{
    var result:     NullInfo
    var errOutcome: Swag.Error
    var value:      maybe string
    catch { value = try nullableStringFailure(74) } into errOutcome
    let err = errOutcome.value()
    result.isNull = value == null
    result.hasErr = err != null
    result.code   = currentErrCode(err)
    return result
}

func catchNullableSliceFailureInfo()->NullInfo
{
    var result:     NullInfo
    var errOutcome: Swag.Error
    var value:      maybe [..] s32
    catch { value = try nullableSliceFailure(75) } into errOutcome
    let err = errOutcome.value()
    result.isNull = value == null
    result.hasErr = err != null
    result.code   = currentErrCode(err)
    return result
}

func dismissNullablePointerFailureInfo()->NullInfo
{
    var result: NullInfo
    let value:  maybe *s32 = catch nullablePointerFailure(76) orelse null
    result.isNull = value == null
    result.hasErr = false
    result.code   = 0
    return result
}

func dismissNullableStringFailureInfo()->NullInfo
{
    var result: NullInfo
    let value:  maybe string = catch nullableStringFailure(77) orelse null
    result.isNull = value == null
    result.hasErr = false
    result.code   = 0
    return result
}

func dismissNullableSliceFailureInfo()->NullInfo
{
    var result: NullInfo
    let value:  maybe [..] s32 = catch nullableSliceFailure(78) orelse null
    result.isNull = value == null
    result.hasErr = false
    result.code   = 0
    return result
}

func chainedTryFailureInfo()->TraceInfo
{
    resetErrorTrace()

    var result:     TraceInfo
    var errOutcome: Swag.Error
    catch { result.value = try chainTryTop() } into errOutcome
    let err = errOutcome.value()
    result.trace  = ErrorTrace
    result.hasErr = err != null
    result.code   = currentErrCode(err)
    return result
}

func deferFailAfterReturnInfo()->TraceInfo
{
    resetErrorTrace()

    var result:     TraceInfo
    var errOutcome: Swag.Error
    catch { result.value = try deferFailAfterReturn() } into errOutcome
    let err = errOutcome.value()
    result.trace  = ErrorTrace
    result.hasErr = err != null
    result.code   = currentErrCode(err)
    return result
}

func errDeferOverrideFailureInfo()->TraceInfo
{
    resetErrorTrace()

    var result:     TraceInfo
    var errOutcome: Swag.Error
    catch { result.value = try errDeferOverrideFailure() } into errOutcome
    let err = errOutcome.value()
    result.trace  = ErrorTrace
    result.hasErr = err != null
    result.code   = currentErrCode(err)
    return result
}

func dismissErrDeferOverrideFailureInfo()->TraceInfo
{
    resetErrorTrace()

    var result: TraceInfo
    result.value  = catch errDeferOverrideFailure() orelse 0
    result.trace  = ErrorTrace
    result.hasErr = false
    result.code   = 0
    return result
}

func aggregateDeferFailInfo()->AggregateTraceInfo
{
    resetErrorTrace()

    var result:     AggregateTraceInfo
    var errOutcome: Swag.Error
    catch { result.value = try aggregateDeferFail() } into errOutcome
    let err = errOutcome.value()
    result.trace  = ErrorTrace
    result.hasErr = err != null
    result.code   = currentErrCode(err)
    return result
}

func errIsAsFailureInfo()->ErrCastInfo
{
    var result:      ErrCastInfo
    var err7Outcome: Swag.Error
    catch alwaysFailTypedVoid(86) into err7Outcome
    let err7 = err7Outcome.value()

    let exactErr = catch cast(maybe *ErrValue, err7) orelse null
    let baseErr  = catch cast(maybe *Swag.BaseError, err7) orelse null
    let otherErr = catch cast(maybe *OtherErrValue, err7) orelse null

    result.exactType     = (err7 is ErrValue)
    result.baseType      = (err7 is Swag.BaseError)
    result.wrongType     = (err7 is OtherErrValue)
    result.exactCastOk   = exactErr != null
    result.baseCastOk    = baseErr != null
    result.wrongCastNull = otherErr == null
    if exactErr != null
    {
        result.code = exactErr.code
    }
    if baseErr != null
    {
        result.messageOk = baseErr.message == "typed error"
    }
    return result
}

func errIsAsNullInfo()->ErrNullCastInfo
{
    var result:      ErrNullCastInfo
    var err8Outcome: Swag.Error
    catch mayFailVoid() into err8Outcome
    let err8 = err8Outcome.value()

    result.exactType     = (err8 is ErrValue)
    result.baseType      = (err8 is Swag.BaseError)
    result.exactCastNull = not (err8 is ErrValue)
    result.baseCastNull  = not (err8 is Swag.BaseError)
    return result
}

func notNullMaybePtr(p: *s32)->maybe *s32 => p

func notNullPointerSuccess()->s32
{
    var storage:      s32        = 91
    let maybePointer: maybe *s32 = notNullMaybePtr(ref storage)
    let ptr = unwrap maybePointer
    #assert(#typeof(ptr) == *s32)
    return deref ptr
}

func notNullSliceSuccess()->s32
{
    var values:     [3] s32        = [4, 5, 6]
    let maybeSlice: maybe [..] s32 = values
    let slice = unwrap maybeSlice
    #assert(#typeof(slice) == #type [..] s32)
    return slice[1] + cast(s32, slice.count)
}

#test
{
    var errOutcome: Swag.Error
    var value:      #decltype(expect propagateExplicitSuccess())
    catch { value = try propagateExplicitSuccess() } into errOutcome
    let err = errOutcome.value()
    Swag.require(value == 42)
    Swag.require(err == null)
}

#test
{
    var errOutcome: Swag.Error
    var value:      #decltype(expect propagateTrySuccess())
    catch { value = try propagateTrySuccess() } into errOutcome
    let err = errOutcome.value()
    Swag.require(value == 51)
    Swag.require(err == null)
}

#test
{
    var errOutcome: Swag.Error
    var value:      #decltype(expect inlineMayFailValue(63))
    catch { value = try inlineMayFailValue(63) } into errOutcome
    let err = errOutcome.value()
    Swag.require(value == 63)
    Swag.require(err == null)
}

#test
{
    var err9Outcome: Swag.Error
    catch propagateTryVoidSuccess() into err9Outcome
    let err9 = err9Outcome.value()
    Swag.require(err9 == null)
}

#test
{
    let info = catchFailureInfo()
    Swag.require(info.value == 0)
    Swag.require(info.hasErr)
    Swag.require(info.code == 17)
}

#test
{
    let info = inlineCatchFailureInfo()
    Swag.require(info.value == 0)
    Swag.require(info.hasErr)
    Swag.require(info.code == 41)
}

#test
{
    let info = catchTryFailureInfo()
    Swag.require(info.value == 0)
    Swag.require(info.hasErr)
    Swag.require(info.code == 18)
}

#test
{
    Swag.require(catchStrictEnumFailureInfo())
}

#test
{
    let info = errIsAsFailureInfo()
    Swag.require(info.exactType)
    Swag.require(info.baseType)
    Swag.require(not info.wrongType)
    Swag.require(info.exactCastOk)
    Swag.require(info.baseCastOk)
    Swag.require(info.wrongCastNull)
    Swag.require(info.code == 86)
    Swag.require(info.messageOk)
}

#test
{
    let info = errIsAsNullInfo()
    Swag.require(not info.exactType)
    Swag.require(not info.baseType)
    Swag.require(info.exactCastNull)
    Swag.require(info.baseCastNull)
}

#test
{
    let value = catchAggregateSuccess()
    Swag.require(value.first == 70)
    Swag.require(value.second == 71)
    Swag.require(value.payload[0] == 72)
    Swag.require(value.payload[1] == 73)
    Swag.require(value.payload[2] == 74)
}

#test
{
    let info = catchAggregateFailureInfo()
    Swag.require(info.value.first == 0)
    Swag.require(info.value.second == 0)
    Swag.require(info.value.payload[0] == 0)
    Swag.require(info.value.payload[1] == 0)
    Swag.require(info.value.payload[2] == 0)
    Swag.require(info.hasErr)
    Swag.require(info.code == 71)
    Swag.require(info.messageOk)
}

#test
{
    var err10Outcome: Swag.Error
    catch propagateExplicitVoidFailure() into err10Outcome
    let err10 = err10Outcome.value()
    Swag.require(err10 != null)
    let err = assume cast (ErrValue, err10)
    Swag.require(err.code == 19)
}

#test
{
    var err11Outcome: Swag.Error
    catch propagateTryBlockVoidFailure() into err11Outcome
    let err11 = err11Outcome.value()
    Swag.require(err11 != null)
    let err = assume cast (ErrValue, err11)
    Swag.require(err.code == 21)
}

#test
{
    var errOutcome: Swag.Error
    var value:      #decltype(expect propagateTrySuccess())
    catch { value = try propagateTrySuccess() } into errOutcome
    let err = errOutcome.value()
    Swag.require(value == 51)
    Swag.require(err == null)
}

#test
{
    var errOutcome: Swag.Error
    var value:      #decltype(expect inlineMayFailValue(64))
    catch { value = try inlineMayFailValue(64) } into errOutcome
    let err = errOutcome.value()
    Swag.require(value == 64)
    Swag.require(err == null)
}

#test
{
    let value = catch aggregateSuccess(80) orelse AggregateResult{}
    Swag.require(value.first == 80)
    Swag.require(value.second == 81)
    Swag.require(value.payload[0] == 82)
    Swag.require(value.payload[1] == 83)
    Swag.require(value.payload[2] == 84)
}

#test
{
    let info = dismissFailureInfo()
    Swag.require(info.value == 0)
    Swag.require(not info.hasErr)
    Swag.require(info.code == 0)
}

#test
{
    let info = inlineDismissFailureInfo()
    Swag.require(info.value == 0)
    Swag.require(not info.hasErr)
    Swag.require(info.code == 0)
}

#test
{
    let info = dismissAggregateFailureInfo()
    Swag.require(info.value.first == 0)
    Swag.require(info.value.second == 0)
    Swag.require(info.value.payload[0] == 0)
    Swag.require(info.value.payload[1] == 0)
    Swag.require(info.value.payload[2] == 0)
    Swag.require(not info.hasErr)
    Swag.require(info.code == 0)
    Swag.require(not info.messageOk)
}

#test
{
    let value = expect mayFailValue(77)
    Swag.require(value == 77)
}

#test
{
    Swag.require(notNullPointerSuccess() == 91)
}

#test
{
    Swag.require(notNullSliceSuccess() == 8)
}

#test
{
    Swag.require(nestedTryHandled() == 23)
}

#test
{
    Swag.require(traceFailCatch() == 124)
}

#test
{
    let info = catchNullablePointerFailureInfo()
    Swag.require(info.isNull)
    Swag.require(info.hasErr)
    Swag.require(info.code == 73)
}

#test
{
    let info = catchNullableStringFailureInfo()
    Swag.require(info.isNull)
    Swag.require(info.hasErr)
    Swag.require(info.code == 74)
}

#test
{
    let info = catchNullableSliceFailureInfo()
    Swag.require(info.isNull)
    Swag.require(info.hasErr)
    Swag.require(info.code == 75)
}

#test
{
    let info = dismissNullablePointerFailureInfo()
    Swag.require(info.isNull)
    Swag.require(not info.hasErr)
    Swag.require(info.code == 0)
}

#test
{
    let info = dismissNullableStringFailureInfo()
    Swag.require(info.isNull)
    Swag.require(not info.hasErr)
    Swag.require(info.code == 0)
}

#test
{
    let info = dismissNullableSliceFailureInfo()
    Swag.require(info.isNull)
    Swag.require(not info.hasErr)
    Swag.require(info.code == 0)
}

#test
{
    let info = chainedTryFailureInfo()
    Swag.require(info.value == 0)
    Swag.require(info.hasErr)
    Swag.require(info.code == 81)
    Swag.require(info.trace == 124)
}

#test
{
    let info = deferFailAfterReturnInfo()
    Swag.require(info.value == 0)
    Swag.require(info.hasErr)
    Swag.require(info.code == 82)
    Swag.require(info.trace == 123)
}

#test
{
    let info = errDeferOverrideFailureInfo()
    Swag.require(info.value == 0)
    Swag.require(info.hasErr)
    Swag.require(info.code == 84)
    Swag.require(info.trace == 123)
}

#test
{
    let info = dismissErrDeferOverrideFailureInfo()
    Swag.require(info.value == 0)
    Swag.require(not info.hasErr)
    Swag.require(info.code == 0)
    Swag.require(info.trace == 123)
}

#test
{
    let info = aggregateDeferFailInfo()
    Swag.require(info.value.first == 0)
    Swag.require(info.value.second == 0)
    Swag.require(info.value.payload[0] == 0)
    Swag.require(info.value.payload[1] == 0)
    Swag.require(info.value.payload[2] == 0)
    Swag.require(info.hasErr)
    Swag.require(info.code == 85)
    Swag.require(info.trace == 12)
}

#test
{
    Swag.require(repeatedCatchFailureSum() == 820)
}

#test
{
    expect tryIfElse(false)
    Swag.require(ErrorTrace == 1)

    expect tryIfElse(true)
    Swag.require(ErrorTrace == 0)
}
