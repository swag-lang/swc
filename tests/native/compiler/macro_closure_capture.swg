#global private

struct MacroClosurePayload
{
    total: s32
}

struct MacroClosureState
{
    total: s32
    step:  s32
}

#[Swag.Macro]
func macroInjectClosureCapture(stmt: #code)
{
    #inject(stmt)
}

#[Swag.Macro]
func macroInjectCallerScopeClosureCapture(stmt: #code)
{
    // Macro-local 'total': injection hygiene must keep it invisible to the
    // closure code injected below, which captures its own 'total'.
    var total = 666
    #inject(stmt)
}

#[Swag.Macro]
func macroInjectCallerScopeAliasClosureCapture(seed: s32, stmt: #code(start: s32))
{
    #inject(stmt, start = seed)
}

func macroClosureCaptureRunTwice(cb: func||()->s32)->s32
{
    let first  = cb()
    let second = cb()
    return first * 10 + second
}

#[Swag.Macro]
func macroClosureCaptureRef(payload: MacroClosurePayload)->s32
{
    let cb = func|ref payload|()->s32
    {
        payload.total += 2
        return payload.total
    }

    let first  = cb()
    let second = cb()
    return first * 10 + second
}

#test
{
    Swag.require(macroClosureCaptureRef(MacroClosurePayload{40}) == 464)
}

#test
{
    var payload = MacroClosurePayload{40}
    macroInjectClosureCapture(#code {
        Swag.require(macroClosureCaptureRunTwice(func|ref payload|()->s32
        {
            payload.total += 2
            return payload.total
        }) == 464)
    })
}

#test
{
    macroInjectClosureCapture(#code {
        func makeCounter(start: s32)->(func||()->s32)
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
    macroInjectCallerScopeClosureCapture()
    {
        func makeCounter(start: s32)->(func||()->s32)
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
    macroInjectCallerScopeAliasClosureCapture(41)
    {
        func makeCounter(seed: s32)->(func||()->s32)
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
    macroInjectCallerScopeAliasClosureCapture(41)
    {
        func makeCounter(seed: s32)->(func||()->s32)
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
    macroInjectCallerScopeAliasClosureCapture(41)
    {
        func makeCounter(seed: s32)->(func||()->s32)
        {
            var state = MacroClosureState{total: seed, step: 2}
            let bias  = 1
            return func|var state, bias|()->s32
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
    macroInjectCallerScopeAliasClosureCapture(41)
    {
        func makeCounter(seed: s32)->(func||()->s32)
        {
            var state = MacroClosureState{total: seed, step: 2}
            return func|var state|()->s32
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
