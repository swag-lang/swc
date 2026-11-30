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
