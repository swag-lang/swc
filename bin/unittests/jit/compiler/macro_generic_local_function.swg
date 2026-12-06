#global private

// A generic local function keeps its own generic parameters when a macro or a
// mixin body is expanded at the call site, whether or not the body calls it.

#[Swag.Macro]
func macroGenericLocalCalled(value: s32)->s32
{
    func twice!{T}(x: T)->T => x + x
    return twice(value)
}

#[Swag.Macro]
func macroGenericLocalUncalled(value: s32)->s32
{
    func twice!{T}(x: T)->T => x + x
    return value + value
}

#[Swag.Macro]
func macroGenericLocalTwoInstances(value: s32)->f64
{
    func twice!{T}(x: T)->T => x + x
    return cast(f64, twice(value)) + twice(0.5)
}

#[Swag.Mixin]
func mixinGenericLocalCalled(value: s32)->s32
{
    func twice!{T}(x: T)->T => x + x
    return twice(value)
}

#[Swag.Mixin]
func mixinGenericLocalUncalled(value: s32)->s32
{
    func twice!{T}(x: T)->T => x + x
    return value + value
}

#test
{
    Swag.require(macroGenericLocalCalled(21) == 42)
    Swag.require(macroGenericLocalUncalled(21) == 42)
    Swag.require(macroGenericLocalTwoInstances(21) == 43.0)
    Swag.require(mixinGenericLocalCalled(21) == 42)
    Swag.require(mixinGenericLocalUncalled(21) == 42)
}
