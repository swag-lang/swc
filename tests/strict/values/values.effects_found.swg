#global #[Swag.StrictSafety]
#global public
using Core

// A function that only its source can call says nothing: what its body does counts, and what this one calls.

private func adds(a, b: u32)->u32 => a + b

private func addsWrapped(a, b: u32)->u32 => a + #wrap b

private func addsLater(a, b: u32)->u32 => adds(a, b)

private func grows(list: *Array!{u32}) { list.add(1) }

private func countsDown(depth: u32)->u32 => depth ? countsDown(depth - 1) : 0

private func isEven(value: u32)->bool => value ? isOdd(value - 1) : true

private func isOdd(value: u32)->bool => value ? isEven(value - 1) : false

func throughAHelper(a, b: u32)->u32
    where never panics
{
    return addsLater(a, b)     // swc-expected-error {{strict_err_effect}}
}

func growsAList(list: *Array!{u32})
    where ends list.buffer
    where never allocates
{
    grows(list)     // swc-expected-error {{strict_err_effect}}
}

func throughACircle(value: u32)->bool
    where never allocates
{
    return isEven(value)     // swc-expected-error {{strict_err_effect}}
}

func dropsAtItsEnd()
    where never waits
{
    var list: Array!{u32}
    discard list.isEmpty()     // swc-expected-error {{strict_err_effect}}
}

func throughAValue(body: func())
    where never allocates
{
    body()     // swc-expected-error {{strict_err_effect}}
}

// Right.
func wraps(a, b: u32)->u32
    where never panics
    where never touches disk => addsWrapped(a, b)

// Right: calling itself does nothing more.
func counts(depth: u32)->u32
    where never allocates => countsDown(depth)
