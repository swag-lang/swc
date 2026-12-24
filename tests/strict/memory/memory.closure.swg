#global #[Swag.StrictSafety]
#global private
using Core

// A closure can change what it captured by 'ref', and the call that receives it is then the event.

func callIt(body: func||())
{
    body()
}

func use(text: string)->u64 => text.count

struct Button
{
    #[Swag.View]
    onClick: maybe func||()
}

func releasedByTheCallee()
{
    var name = String.from("a")
    let text = name.toString()
    callIt(func|ref name|() { name.clear(); })
    discard use(text)     // swc-expected-error {{strict_err_ended_view}}
}

func releasedByALocalClosure()
{
    var name  = String.from("a")
    let text  = name.toString()
    let clear = func|ref name|() { name.clear(); }
    clear()
    discard use(text)     // swc-expected-error {{strict_err_ended_view}}
}

func captureOutlivesItsVariable(button: *Button)
{
    var count = 0
    button.onClick = func|ref count|() { count += 1; }     // swc-expected-error {{strict_err_escaping_view}}
}

func capturedViewEnds()
{
    var name  = String.from("a")
    let text  = name.toString()
    let shows = func|text|() { discard use(text); }
    name.clear()
    shows()     // swc-expected-error {{strict_err_ended_view}}
}

// Right: the closure only reads what it captured.
func readByTheCallee()
{
    var name = String.from("a")
    let text = name.toString()
    callIt(func|ref name|() { discard name.isEmpty(); })
    discard use(text)
}

// Right: the view is taken after the call.
func takenAfterTheCall()
{
    var name = String.from("a")
    callIt(func|ref name|() { name.clear(); })
    let text = name.toString()
    discard use(text)
}

// Right: the closure ends with the variable that it captured.
func localClosure()->u32
{
    var count = 0_u32
    let next  = func|ref count|() { count += 1; }
    next()
    next()
    return count
}
