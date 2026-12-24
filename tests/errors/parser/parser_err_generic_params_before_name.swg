#global private

// A generic list follows the declared name, with the delimiter an instantiation uses.
// The previous spelling puts it between the keyword and the name, where it reads like the
// parameters of an anonymous function.

func(T) legacyFunction(value: T)->T => value                 // swc-expected-error {{parser_err_generic_params_before_name}}
func(var T) legacyMarked(value: T)->T => value               // swc-expected-error {{parser_err_generic_params_before_name}}
func(T, Count: s32) const legacyModifier(value: T) => value  // swc-expected-error {{parser_err_generic_params_before_name}}
struct(T, Count: s32 = 4) LegacyBuffer { values: [Count] T } // swc-expected-error {{parser_err_generic_params_before_name}}
union(T) LegacyUnion { value: T }                            // swc-expected-error {{parser_err_generic_params_before_name}}

impl LegacyBuffer
{
    mtd(U) legacyMethod(value: U) => value                   // swc-expected-error {{parser_err_generic_params_before_name}}
}

// Anonymous functions keep the parenthesised list after 'func'.
func lambdas()
{
    let first  = func(x: s32) => x
    let second = func(x, y: s32) { return x + y }
}
