#global namespace MacroGenericLocalCrossFile

// The expansions live in 'macro_generic_local_cross_file_use.swg'. Each one clones the
// local function into that file's syntax tree, which must then be read through that tree.

#[Swag.Macro]
func macTwice(value: s32)->s32
{
    func twice!{T}(x: T)->T => x + x
    return twice(value)
}

#[Swag.Mixin]
func mixTwice(value: s32)->s32
{
    func twice!{T}(x: T)->T => x + x
    return twice(value)
}

#[Swag.Macro]
func macTwoInstances(value: s32)->f64
{
    func twice!{T}(x: T)->T => x + x
    return cast(f64, twice(value)) + twice(0.5)
}
