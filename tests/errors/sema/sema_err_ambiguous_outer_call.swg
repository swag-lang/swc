#global private

// A function that a block declares is not passed over for one of the same name around the block.

func outerWiden(value: s32)->s32 => value
func outerOther(value: s32)->s32 => value
func outerNone(value: s32)->s32  => value

func callOuterBetter()->s32
{
    func outerWiden(value: s64)->s32 => cast(s32, value)
    return outerWiden(10_s32)     // swc-expected-error {{ambiguous call of 'outerWiden'}}
}

func callOuterOnly()->s32
{
    func outerOther(value: string)->s32 => cast(s32, value.count)
    return outerOther(10_s32) + outerOther("one")     // swc-expected-error {{sema_err_ambiguous_outer_call}}
}

// The local function answers what it can alone.
func callLocal()->s32
{
    func outerNone(value: string)->s32 => cast(s32, value.count)
    return outerNone("one")
}
