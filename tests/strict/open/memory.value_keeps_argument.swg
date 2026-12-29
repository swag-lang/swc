#global #[Swag.StrictSafety]
#global public

// The value that a call goes through can keep an argument in what it captured. Nothing says it: the call, the function that makes it
// and the creation of the closure are accepted, and the holder leaves with a view of a local.

alias Receive = func||(value: s32)

struct Holder
{
    #[Swag.View]
    ptr: maybe *s32
    #[Swag.View]
    run: maybe Receive
}

func pass(p: *s32, invoke: func||(*s32))
{
    invoke(p)
}

func address()->Holder
{
    var holder = Holder{}
    let keeper: func||(*s32) = func|ref holder|(p: *s32) { holder.ptr = p }     // swc-expected-error {{strict_err_escaping_view}}
    var value = 0
    pass(ref value, keeper)
    return holder
}

// The same with a closure, which the call of a function that is not private refuses today for this reason alone.
func closure()->Holder
{
    var holder = Holder{}
    let keeper: func||(Receive) = func|ref holder|(receive: Receive) { holder.run = receive }     // swc-expected-error {{strict_err_escaping_view}}
    var count = 0
    give(func|ref count|(value: s32) { count += value }, keeper)
    return holder
}

private func give(receive: Receive, invoke: func||(Receive))
{
    invoke(receive)
}
