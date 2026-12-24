#global private

// A bare name is a type parameter and 'Name: Type' a value parameter: no 'var' or 'const' marker.

func markedType!{var T}(value: T)->T => value               // swc-expected-error {{parser_err_generic_param_marker}}
func markedValue!{T, const Count: s32}() => 0               // swc-expected-error {{parser_err_generic_param_marker}}
struct MarkedBox!{var T} { value: T }                       // swc-expected-error {{parser_err_generic_param_marker}}
struct MarkedBuffer!{T, const Count: s32} { values: [Count] T } // swc-expected-error {{parser_err_generic_param_marker}}
