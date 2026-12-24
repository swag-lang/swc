#global private

struct JitMacroClosurePayload
{
    total: s32
}

struct JitMacroClosureState
{
    total: s32
    step:  s32
}

#[Swag.Macro]
func jitMacroInjectClosureCapture(stmt: #code)
{
    #inject(stmt)
}

#[Swag.Macro]
func jitMacroInjectCallerScopeClosureCapture(stmt: #code)
{
    // Macro-local 'total': injection hygiene must keep it invisible to the
    // closure code injected below, which captures its own 'total'.
    var total = 666
    #inject(stmt)
}

#[Swag.Macro]
func jitMacroInjectCallerScopeAliasClosureCapture(seed: s32, stmt: #code(start: s32))
{
    #inject(stmt, start = seed)
}

func jitMacroClosureCaptureRunTwice(cb: func||()->s32)->s32
{
    let first  = cb()
    let second = cb()
    return first * 10 + second
}

#[Swag.Macro]
func macroClosureCaptureValue(value: s32)->s32
{
    let cb = func|value|()->s32
    {
        return value + 1
    }

    return cb()
}

#test
{
    Swag.require(macroClosureCaptureValue(20 + 21) == 42)
}

#test
{
    var payload = JitMacroClosurePayload{40}
    jitMacroInjectClosureCapture(#code {
        Swag.require(jitMacroClosureCaptureRunTwice(func|ref payload|()->s32
        {
            payload.total += 2
            return payload.total
        }) == 464)
    })
}

#test
{
    jitMacroInjectClosureCapture(#code {
        func makeCounter(start: s32)->func||()->s32
        {
            var total = start
            return func|var total|()->s32
            {
                total += 1
                return total
            }
        }

        let cb = makeCounter(41)
        Swag.require(cb() == 42)
        Swag.require(cb() == 43)
    })
}

#test
{
    jitMacroInjectCallerScopeClosureCapture()
    {
        func makeCounter(start: s32)->func||()->s32
        {
            var total = start
            return func|var total|()->s32
            {
                total += 1
                return total
            }
        }

        let cb = makeCounter(41)
        Swag.require(cb() == 42)
        Swag.require(cb() == 43)
    }
}

#test
{
    jitMacroInjectCallerScopeAliasClosureCapture(41)
    {
        func makeCounter(seed: s32)->func||()->s32
        {
            var total = seed
            return func|var total|()->s32
            {
                total += 1
                return total
            }
        }

        let cb = makeCounter(start)
        Swag.require(cb() == 42)
        Swag.require(cb() == 43)
    }
}

#test
{
    jitMacroInjectCallerScopeAliasClosureCapture(41)
    {
        func makeCounter(seed: s32)->func||()->s32
        {
            var total = seed
            let step  = 2
            return func|var total, step|()->s32
            {
                total += step
                return total
            }
        }

        let cb = makeCounter(start)
        Swag.require(cb() == 43)
        Swag.require(cb() == 45)
    }
}

#test
{
    jitMacroInjectCallerScopeAliasClosureCapture(41)
    {
        func makeCounter(seed: s32)->func||()->s32
        {
            var state = JitMacroClosureState{total: seed, step: 2}
            let bias  = 1
            return func|state, bias|()->s32
            {
                state.total += state.step
                return state.total + bias
            }
        }

        let cb = makeCounter(start)
        Swag.require(cb() == 44)
        Swag.require(cb() == 46)
    }
}

#test
{
    jitMacroInjectCallerScopeAliasClosureCapture(41)
    {
        func makeCounter(seed: s32)->func||()->s32
        {
            var state = JitMacroClosureState{total: seed, step: 2}
            return func|state|()->s32
            {
                state.total += state.step
                return state.total
            }
        }

        let cb = makeCounter(start)
        Swag.require(cb() == 43)
        Swag.require(cb() == 45)
    }
}
