#global namespace MacroGenericLocalRelay

// Each relay expands the macros of 'macro_generic_local_relay_decl.swg' its own way: a macro
// and an inline function clone them again at their call site, a generic function clones them
// into each of its instances.

#[Swag.Macro]
func macRelay(value: s32)->s32
{
    return macTwice(value) + mixTwiceDefault(value)
}

#[Swag.Inline]
func inlineRelay(value: s32)->s32
{
    return macTwice(value) + mixTwiceDefault(value)
}

func genericRelay!{T}(value: T)->s32
{
    let v = cast(s32, value)
    return macTwice(v) + mixTwiceDefault(v)
}
