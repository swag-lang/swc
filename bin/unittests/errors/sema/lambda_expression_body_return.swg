#global private

// The expression body of a function literal is checked against the return type the literal declares
// or is bound to, like the operand of a 'return'.

struct LambdaBodyPair
{
    a, b: u32
}

#test
{
    let declared = func()->s32 => "text"     // swc-expected-error {{sema_err_cannot_cast}}
    discard declared
}

#test
{
    let structure = func()->LambdaBodyPair => 3.5     // swc-expected-error {{sema_err_cannot_cast}}
    discard structure
}

#test
{
    let closure = func||()->bool => "text"     // swc-expected-error {{sema_err_cannot_cast}}
    discard closure
}

#test
{
    let bound: func(u8)->u8 = func(_) => 300     // swc-expected-error {{sema_err_literal_overflow}}
    discard bound
}

#test
{
    let nothing = func()->void => 5     // swc-expected-error {{sema_err_return_value_in_void}}
    discard nothing
}

#test
{
    let nothing: func() = func() => 5     // swc-expected-error {{sema_err_return_value_in_void}}
    discard nothing
}
