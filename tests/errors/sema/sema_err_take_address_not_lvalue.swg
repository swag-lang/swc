#global private

#[Swag.Macro]
func captureDefaultByAddress(value: u32 = 17)
{
    let callback = func|ref value|() {}     // swc-expected-error {{sema_err_take_address_not_lvalue}}
    callback()
}

#test
{
    captureDefaultByAddress()
}

#test
{
    var x = 0
    var y = ref (x + 1)     // swc-expected-error {{sema_err_take_address_not_lvalue}}
}

#test
{
    struct AA { x: s32 }
    var st: AA
    var z = ref st.x
    var w = ref (st.x + 1)     // swc-expected-error {{sema_err_take_address_not_lvalue}}
}

#test
{
    var x: s32
    var p = ref x
    var q = ref (ref x)     // swc-expected-error {{sema_err_take_address_not_lvalue}}
}

#test
{
    var A  = 10_s32
    var PA = ref A
    var PB = ref (A + 1)     // swc-expected-error {{sema_err_take_address_not_lvalue}}
}

#test
{
    var a: [4] s32
    var p = ref (a[0] + 1)     // swc-expected-error {{sema_err_take_address_not_lvalue}}
}

#test
{
    struct B { y: s32 }
    struct C { b: B }
    var c: C
    var q = ref (c.b.y + 1)     // swc-expected-error {{sema_err_take_address_not_lvalue}}
}

#test
{
    var x: s32
    var y = ref (x + x)     // swc-expected-error {{sema_err_take_address_not_lvalue}}
}

#test
{
    var a: [4] s32
    var i = 1_s32
    var p = ref (a[i] + 1)     // swc-expected-error {{sema_err_take_address_not_lvalue}}
}

#test
{
    // '#move' needs an addressable lvalue, like '&'.
    struct DD { x: s32 }
    func takeMove(v: #move DD) { discard v }
    func makeDD(x: s32)->DD { return DD{x} }
    var i = 1_s32
    takeMove(#move makeDD(i))     // swc-expected-error {{sema_err_take_address_not_lvalue}}
}
