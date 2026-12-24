#global private

// A method of a 'private impl' belongs to its type, so another file calls it neither directly
// nor through a 'with' subject. An overload set keeps the overloads this file can reach.
#test
{
    var s: AccessSafe
    Swag.require(s.pick(1) == 5)
}

#test
{
    var s: AccessSafe
    discard s.secret()     // swc-expected-error {{sema_err_method_private}}
}

#test
{
    with var s: AccessSafe
    {
        discard .secret()     // swc-expected-error {{sema_err_method_private}}
    }
}

#test
{
    var s: AccessSafe
    Swag.require(AccessColor.code(AccessColor.Red) == 7)
    Swag.require(AccessColor.keyOf(s) == 5)
}

#test
{
    discard AccessColor.secretCode(AccessColor.Red)     // swc-expected-error {{sema_err_method_private}}
}

#test
{
    discard ref AccessColor.secretCode     // swc-expected-error {{sema_err_method_private}}
}

#test
{
    const visiblePick = #run AccessColor.pick(1_s32)
    const localPick   = #run AccessColor.pickLocal()
    #assert(visiblePick == 9)
    #assert(localPick == 3)
}
