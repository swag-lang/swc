#global private

#[Swag.Macro]
func localGenericSignature!{T}(value: T)->T
{
    func typedIdentity(input: T)->T
    {
        return input
    }

    return typedIdentity(value)
}

#[Swag.Macro]
func localMacroRelay(seed: s32)->s32
{
    func emit(value: s32)->s32
    {
        return value * 2
    }

    return emit(seed)
}

#[Swag.Macro]
func aliasBounce(value: s32)->s32
{
    return value + 1
}

#[Swag.Macro]
func localNestedShadow(seed: s32)->s32
{
    // 'pick' has its own 'value' parameter: 'value' inside 'aliasBounce'
    // must resolve to that macro's own parameter, not to this local function's
    // same-named parameter at the expansion site.
    func pick(seed: s32, _: s32)->s32
    {
        return aliasBounce(seed)
    }

    return pick(seed, 1000)
}

func forcedLocalMacroRelay(seed: s32)->s32
{
    #[Swag.Macro]
    func emit(value: s32)->s32
    {
        return value * 3
    }

    return emit(seed)
}

#test
{
    Swag.require(localGenericSignature(41) == 41)
}

#test
{
    Swag.require(localMacroRelay(21) == 42)
}

#test
{
    Swag.require(localNestedShadow(41) == 42)
}

#test
{
    Swag.require(forcedLocalMacroRelay(14) == 42)
}

// Tests for #inject inside a for loop inside a local function.
// Verifies the codegen fix for inline-label placement in locally-compiled functions.
// This is the exact pattern a macro uses to partition work across local functions.
#[Swag.Macro]
func localForMacroInject(count: s32, contextData: maybe *void = null, stmt: #code(data: maybe *void, data2: maybe *void))
{
    func doWork(n: s32, ctxData: maybe *void)
    {
        for _ in n
        {
            #inject(stmt, data = ctxData, data2 = ctxData)
        }
    }

    doWork(count, contextData)
}

#test
{
    // Verify that #inject inside a for loop in a local function runs correctly
    var runs = 0
    localForMacroInject(3, ref runs)
    {
        discard Swag.atomicAdd(cast(*s32, unwrap data), 1)
    }
    Swag.require(runs == 3)
}

// Verifies two-level nested macro injection (outer macro → local-function for loop)
// correctly handles 'return' inside the injected code block via doneLabel placement.
#[Swag.Macro]
func parallelVisitLike(ctxData: maybe *void = null, stmt: #code(ctx: maybe *void, ctx2: maybe *void))
{
    func doWork(payload: maybe *void)
    {
        for _ in 3
        {
            #inject(stmt, ctx = payload, ctx2 = payload)
        }
    }
    doWork(ctxData)
}

#[Swag.Macro]
func outerMacroDoubleInject(ctxData: maybe *void = null, stmt: #code(data: maybe *void))
{
    parallelVisitLike(ctxData)
    {
        // Hygiene: this block resolves in the outer macro's scope, so 'stmt'
        // is the outer macro's parameter; 'ctx' is the bound block parameter.
        #inject(stmt, data = ctx)
    }
}

#test
{
    var c = 0
    outerMacroDoubleInject(ref c)
    {
        discard Swag.atomicAdd(cast(*s32, unwrap data), 1)
    }
    Swag.require(c == 3)
}
