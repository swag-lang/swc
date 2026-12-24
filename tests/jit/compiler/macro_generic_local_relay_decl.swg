#global namespace MacroGenericLocalRelay

// The macros are relayed by 'macro_generic_local_relay_relay.swg' and expanded from
// 'macro_generic_local_relay_use.swg' and 'macro_generic_local_relay_use2.swg'. Each expansion
// clones the local generic into another file's syntax tree, and the clone keeps this file's
// source view.

#[Swag.Macro]
func macTwice(value: s32)->s32
{
    func twice!{T}(x: T)->T => x + x
    return twice(value)
}

#[Swag.Mixin]
func mixTwiceDefault(value: s32)->s32
{
    func twice!{T}(x: T = 5)->T => x + x
    return twice(value) + twice()
}
