#global #[Swag.StrictSafety]
#global public

// The value that a call goes through cannot say that its argument stays. So a closure that keeps one in what it captured, or in a variable of
// the program, is refused where it is made: the caller would leave with a view of a local.

alias Receive = func||(value: s32)

tls var gLast: maybe *s32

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

// The same when the argument that stays is a closure.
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

func intoVariable()
{
    var count = 0
    let keeper: func||(*s32) = func|ref count|(p: *s32)     // swc-expected-error {{strict_err_escaping_view}}
    {
        count += 1
        gLast = p
    }
    discard keeper
}

// The closure is refused where it is made, even when only its function calls it.
func direct()
{
    var holder = Holder{}
    let keeper: func||(*s32) = func|ref holder|(p: *s32) { holder.ptr = p }     // swc-expected-error {{strict_err_escaping_view}}
    var value = 0
    keeper(ref value)
}

// Right: the closure keeps what the argument holds, and not the argument.
func count()->s32
{
    var total = 0
    let keeper: func||(*s32) = func|ref total|(p: *s32) { total += deref p }
    var value = 1
    pass(ref value, keeper)
    return total
}

// Right: what it keeps is what it captured itself.
func captured()
{
    var holder = Holder{}
    var other = 0
    let keeper: func||(*s32) = func|ref holder, ref other|(p: *s32)
    {
        other += deref p
        holder.ptr = ref other
    }
    var value = 0
    pass(ref value, keeper)
}
