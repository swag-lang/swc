#global private

// Every dereference needs a pointer operand.

#test
{
    var value: s32
    let bad = deref value     // swc-expected-error {{sema_err_deref_operand_type}}
}

#test
{
    var a = [1, 2, 3]
    var b = deref a     // swc-expected-error {{sema_err_deref_operand_type}}
}

#test
{
    var c = deref "abc"     // swc-expected-error {{sema_err_deref_operand_type}}
}
