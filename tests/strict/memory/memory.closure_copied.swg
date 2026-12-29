#global #[Swag.StrictSafety]
#global private
using Core

// A closure goes with the value that has it, through a copy and through a call that returns the value.

struct Button
{
    #[Swag.View]
    onClick: maybe func||()
}

struct Reader
{
    #[Swag.View]
    read: func||()->u64
}

func use(text: string)->u64 => text.count

func sameReader(reader: Reader)->Reader
    where result from reader => reader

func textOf(read: func||()->string)->string
    where result from read
{
    discard read()
    return ""
}

func copiedStruct()
{
    var name  = String.from("a")
    let text  = name.toString()
    let one   = Button{func|ref name|() { name.clear() }}
    let two   = one
    let click = unwrap two.onClick
    click()
    discard use(text)     // swc-expected-error {{strict_err_ended_view}}
}

func copiedInPlace()
{
    var name  = String.from("a")
    let text  = name.toString()
    let one   = Button{func|ref name|() { name.clear() }}
    var two: Button
    two = one
    let click = unwrap two.onClick
    click()
    discard use(text)     // swc-expected-error {{strict_err_ended_view}}
}

func oneOfTwo(isFirst: bool)
{
    var name  = String.from("a")
    var other = String.from("b")
    let text  = name.toString()
    let one   = Button{func|ref name|() { name.clear() }}
    let two   = Button{func|ref other|() { other.clear() }}
    var last  = two
    if isFirst { last = one }
    let click = unwrap last.onClick
    click()
    discard use(text)     // swc-expected-error {{strict_err_ended_view}}
}

func resultOfACall()
{
    var name   = String.from("a")
    let reader = sameReader(Reader{func|ref name|()->u64 { name.clear()
        return 0 }})
    let text   = name.toString()
    discard reader.read()
    discard use(text)     // swc-expected-error {{strict_err_ended_view}}
}

func shownByAClosure()
{
    var name = String.from("a")
    let view = name.toString()
    let text = textOf(func|view|()->string => view)
    name.clear()
    discard use(text)     // swc-expected-error {{strict_err_ended_view}}
}

func resultEnds()
{
    var name   = String.from("a")
    let view   = name.toString()
    let reader = sameReader(Reader{func|view|()->u64 => view.count})
    name.clear()
    let read = reader.read     // swc-expected-error {{strict_err_ended_view}}
    discard read()
}
