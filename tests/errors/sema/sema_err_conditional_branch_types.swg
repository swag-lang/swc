#global private

#test
{
    var flag  = true
    var count = 1_s32
    let mixed = flag ? count : "text"     // swc-expected-error {{sema_err_conditional_branch_types}}
}

#test
{
    var flag  = false
    let mixed = flag ? true : "no"     // swc-expected-error {{sema_err_conditional_branch_types}}
}

#test
{
    var flag  = true
    let mixed = flag ? -1 : 0xFFFFFFFFFFFFFFFF     // swc-expected-error {{sema_err_conditional_branch_types}}
}

// The literals of the inner branches name some members and not others: they are compared, and
// refused, without looking for the name of a member that has none.
#test
{
    struct Point { x, y: s32 }

    var kind         = 1_s32
    var x            = 3_s32
    let point: Point = kind == 0 ? {x, x} : kind == 1 ? {x, 7} : {7, x}     // swc-expected-error {{sema_err_conditional_branch_types}}
}
