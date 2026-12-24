#global private

#[Swag.Safety(.Assume, true)]
func assumeWrongNullPointer(value: maybe any)
{
    // swc-expected-error@(+1) {{safety_err_runtime}}
    let pointer = assume cast (maybe *s32, value)
    discard pointer
}

#test
{
    let absent: maybe *s64 = null
    assumeWrongNullPointer(absent)
}

#[Swag.DynCast]
struct CheckedDynamicBase { value: s32 }
struct CheckedDynamicChild { using base: CheckedDynamicBase; extra: s32 }

#[Swag.Safety(.Assume, true)]
func assumeDynamicChild(value: *CheckedDynamicBase)
{
    // swc-expected-error@(+1) {{safety_err_runtime}}
    let child = assume cast (*CheckedDynamicChild, value)
    discard child
}

#test
{
    var value: CheckedDynamicBase
    assumeDynamicChild(ref value)
}

#[Swag.Safety(.Assume, true)]
func assumePresentChild(value: maybe *CheckedDynamicBase)
{
    // swc-expected-error@(+1) {{safety_err_runtime}}
    let child = assume cast (*CheckedDynamicChild, value)
    discard child
}

#test
{
    assumePresentChild(null)
}

#[Swag.Safety(.Assume, false)]
func tryDynamicChild(value: *CheckedDynamicBase)->maybe *CheckedDynamicChild
{
    return (catch cast(maybe *CheckedDynamicChild, value) orelse null)
}

#test
{
    var value: CheckedDynamicBase
    Swag.require(tryDynamicChild(ref value) == null)
}
