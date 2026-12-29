#global private

func old!{T}(value: T)->T where T == s32 => value // swc-expected-error {{parser_err_constraint_introducer}}
struct Old!{N: u32} where N > 0 { values: [N] u32 } // swc-expected-error {{parser_err_constraint_introducer}}
