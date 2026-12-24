#global private

// Inlining into a test must preserve the callee's 'try', even though a 'try'
// written directly in the test is an 'expect'. Both handler orders exercise this.
struct InlineError
{
    using base: Swag.BaseError
    code:       s32
}

#[Swag.NoInline]
func raiseError() fail
{
    fail InlineError{base: Swag.BaseError{"inline failure"}, code: 7}
}

#[Swag.NoInline]
func succeeds(ok: bool)->bool => ok

#[Swag.Inline]
func checkedVoid(ok: bool) fail
{
    if not succeeds(ok)
    {
        try raiseError()
    }
}

#[Swag.Inline]
func checkedValue(ok: bool)->s32 fail
{
    if not succeeds(ok)
    {
        try raiseError()
    }
    return 42
}

#test
{
    var errOutcome: Swag.Error
    catch checkedVoid(false) into errOutcome
    let err = errOutcome.value()
    Swag.require((err is InlineError))
    Swag.require(assume cast(InlineError, err).code == 7)
    expect checkedVoid(true)
}

#test
{
    expect checkedVoid(true)
    var errOutcome: Swag.Error
    catch checkedVoid(false) into errOutcome
    let err = errOutcome.value()
    Swag.require((err is InlineError))
}

#test
{
    let value = expect checkedValue(true)
    Swag.require(value == 42)
    var errOutcome: Swag.Error
    discard catch checkedValue(false) into errOutcome
    let err = errOutcome.value()
    Swag.require((err is InlineError))
}

#test
{
    var errOutcome: Swag.Error
    discard catch checkedValue(false) into errOutcome
    let err = errOutcome.value()
    Swag.require((err is InlineError))
    let value = expect checkedValue(true)
    Swag.require(value == 42)
}

#[Swag.Macro]
func raiseFromMacro() fail
{
    try raiseError()
}

#[Swag.Macro]
func injectStatement(stmt: #code)
{
    #inject(stmt)
}

#[Swag.Inline]
func checkedMacro() fail
{
    try raiseFromMacro()
}

#[Swag.Inline]
func checkedInjection() fail
{
    injectStatement(#code { try raiseError() })
}

#test
{
    var errOutcome: Swag.Error
    catch checkedMacro() into errOutcome
    let err = errOutcome.value()
    Swag.require((err is InlineError))
}

#test
{
    var errOutcome: Swag.Error
    catch checkedInjection() into errOutcome
    let err = errOutcome.value()
    Swag.require((err is InlineError))
}

#[Swag.Inline]
func identity(value: s32)->s32 => value

// Successful test-owned 'try' calls also work with safety guards disabled.
// Terminal failures through substitution and injection run in subprocess tests.
#[Swag.Safety(.Expect, false)]
#test
{
    var reached = false
    defer Swag.require(reached)
    let value = identity(expect checkedValue(true))
    Swag.require(value == 42)
    reached = true
}

#[Swag.Safety(.Expect, false)]
#test
{
    var reached = false
    defer Swag.require(reached)
    injectStatement(#code { expect checkedVoid(true) })
    reached = true
}
