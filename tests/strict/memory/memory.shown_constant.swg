#global #[Swag.StrictSafety]
#global private
using Core

// A variable that shows a constant at the time of an end loses nothing. One element, or one path, says nothing of the others.

struct Pair
{
    #[Swag.View]
    texts: [2] string = ["", ""]
}

func use(value: u32)
{
    discard value
}

func first()
{
    var name  = String.from("ab")
    var texts: [2] string = ["", ""]
    texts[0] = name.toString()
    name.clear()
    texts[1] = "b"
    use(texts[0][0])     // swc-expected-error {{strict_err_ended_view}}
}

func inField()
{
    var name = String.from("ab")
    var pair: Pair
    pair.texts[0] = name.toString()
    name.clear()
    pair.texts[1] = "b"
    use(pair.texts[0][0])     // swc-expected-error {{strict_err_ended_view}}
}

func before()
{
    var name = String.from("ab")
    var texts: [2] string = ["", ""]
    texts[0] = name.toString()
    texts[1] = "b"
    name.clear()
    use(texts[0][0])     // swc-expected-error {{strict_err_ended_view}}
}

func atIndex(k: u64)
    when k < 2
{
    var name = String.from("ab")
    var texts: [2] string = ["", ""]
    texts[k] = name.toString()
    texts[0] = "b"
    name.clear()
    use(texts[k][0])     // swc-expected-error {{strict_err_ended_view}}
}

func inLoop(count: u64)
{
    var name = String.from("ab")
    var text = ""
    for _ in count
    {
        use(text.count != 0 ? 1 : 0)     // swc-expected-error {{strict_err_ended_view}}

        name.clear()
        name.append("cd")
        text = name.toString()
        if count > 3
        {
            name.clear()
        }
    }
}

struct Plain
{
    #[Swag.View]
    text: string = ""
}

func fills(plain: *Plain, name: *String)
    where plain keeps name
{
    plain.text = name.toString()
}

func throughACall()
{
    var name  = String.from("ab")
    var plain = Plain{""}
    fills(ref plain, ref name)
    name.clear()
    use(plain.text[0])     // swc-expected-error {{strict_err_ended_view}}
}

func throughAnAddress()
{
    var name  = String.from("ab")
    var plain = Plain{""}
    let shown = ref plain
    shown.text = name.toString()
    name.clear()
    use(plain.text[0])     // swc-expected-error {{strict_err_ended_view}}
}

func readBefore()
{
    var name  = String.from("ab")
    var plain = Plain{""}
    plain.text = name.toString()
    let text   = plain.text
    plain.text = ""
    name.clear()
    use(text[0])     // swc-expected-error {{strict_err_ended_view}}
}

func copied()
{
    var name  = String.from("ab")
    var plain = Plain{name.toString()}
    let other = plain
    plain.text = ""
    name.clear()
    use(other.text[0])     // swc-expected-error {{strict_err_ended_view}}
}

func swappedInLoop(count: u64)
{
    var name  = String.from("ab")
    var first  = ""
    var second = ""
    for _ in count
    {
        name.clear()
        use(first.count != 0 ? 1 : 0)     // swc-expected-error {{strict_err_ended_view}}
        first  = second     // swc-expected-error {{strict_err_ended_view}}
        second = name.toString()
    }
}

// Right: the text is replaced on the only path that takes it.
func oneBranch(isGiven: bool)
{
    var name = String.from("ab")
    var text = ""
    if isGiven
    {
        text = name.toString()
        use(text.count != 0 ? 1 : 0)
        text = ""
    }

    name.clear()
    use(text.count != 0 ? 1 : 0)
}

struct Shower
{
    #[Swag.View]
    text: maybe string

    #[Swag.View]
    other: maybe *u8
}

func showerOf(text: string)->Shower
    where result from text
{
    return {text: text, other: null}
}

// Wrong: the result of the call replaces the constant.
func afterAResult()->u64
{
    var name   = String.from("name")
    var shower = Shower{text: null, other: null}
    shower = showerOf(name.toString())
    name.clear()
    return shower.text ? shower.text.count + shower.text[0] : 0     // swc-expected-error {{strict_err_ended_view}}
}
