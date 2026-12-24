#global private

// Inline, NoInline, Macro and Mixin describe how one function is called. A function
// declared in the body of another chooses its own and does not inherit them.

#[Swag.Inline]
func inlineWithMixinLocal(x: s32)->s32
{
    #[Swag.Mixin]
    func inc(v: s32)->s32
    {
        return v + 1
    }

    return inc(x)
}

#[Swag.Inline]
func inlineWithMacroLocal(x: s32)->s32
{
    #[Swag.Macro]
    func twice(v: s32)->s32
    {
        return v * 2
    }

    return twice(x)
}

#[Swag.NoInline]
func noInlineWithInlineLocal(x: s32)->s32
{
    #[Swag.Inline]
    func dec(v: s32)->s32
    {
        return v - 1
    }

    return dec(x)
}

#[Swag.Inline]
func inlineWithPlainLocal()->*const Swag.TypeInfoFunc
{
    func plain(v: s32)->s32
    {
        return v
    }

    return cast(*const Swag.TypeInfoFunc, #typeof(plain))
}

#[Swag.NoInline]
func noInlineWithPlainLocal()->*const Swag.TypeInfoFunc
{
    func plain(v: s32)->s32
    {
        return v
    }

    return cast(*const Swag.TypeInfoFunc, #typeof(plain))
}

#test
{
    Swag.require(inlineWithMixinLocal(1) == 2)
    Swag.require(inlineWithMacroLocal(3) == 6)
    Swag.require(noInlineWithInlineLocal(5) == 4)

    // The local function carries none of its parent's attributes.
    Swag.require(inlineWithPlainLocal().attributes.count == 0)
    Swag.require(noInlineWithPlainLocal().attributes.count == 0)
}
