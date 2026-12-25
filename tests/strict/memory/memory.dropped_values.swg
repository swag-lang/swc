#global #[Swag.StrictSafety]
#global private
using Core

// `drops T` says that a call ends what the values that it is given own. An assignment to an element, a swap and a sort do it: the
// storage of the values stays, so that `ends` says too much, and a list of numbers could not be read after its sort.

func exchange!{T}(left, right: *T)
    where left keeps right
    where right keeps left
    where drops T
{
    let value = #relocate deref left
    deref left  = #relocate deref right
    deref right = #relocate value
}

func replace!{T}(values: [..] T, value: T)
    where drops T
{
    values[0] = value
}

func wrongExchange()
{
    var left  = String.from("a")
    var right = String.from("b")
    let text  = left.toString()
    exchange(ref left, ref right)
    right.clear()
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func wrongReplace(values: [..] String)
{
    let text = values[0].toString()
    replace(values, String.from("c"))
    discard text.count     // swc-expected-error {{strict_err_ended_view}}
}

func numbersExchanged(values: [..] u32)->u32
{
    let first = ref values[0]
    exchange(first, ref values[1])
    return deref first + values[0]
}

func numbersReplaced(values: [..] u32)->u32
{
    let last = ref values[values.count - 1]
    replace(values, 4)
    return deref last
}
