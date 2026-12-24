#global #[Swag.StrictSafety]
#global private
using Core

// Variables that are copied to each other have the same origins, and so does what is reached through a pointer.

func use(text: string)->u64 => text.count

func copied()
{
    var name  = String.from("a")
    let left  = name.toString()
    let right = left
    name.clear()
    discard use(right)     // swc-expected-error {{strict_err_ended_view}}
}

func throughPointer()
{
    var name  = String.from("a")
    var text  = ""
    let shown = ref text
    deref shown = name.toString()
    name.clear()
    discard use(text)     // swc-expected-error {{strict_err_ended_view}}
}

func throughOwnerPointer()
{
    var name  = String.from("a")
    let text  = name.toString()
    let owner = ref name
    owner.clear()
    discard use(text)     // swc-expected-error {{strict_err_ended_view}}
}

func inAList()
{
    var name = String.from("a")
    var all: Array!{string}
    all.add(name.toString())
    name.clear()
    discard use(all[0])     // swc-expected-error {{strict_err_ended_view}}
}

func inAnArray()
{
    var name = String.from("a")
    var all: [2] string = ["", ""]
    all[1] = name.toString()
    name.clear()
    discard use(all[1])     // swc-expected-error {{strict_err_ended_view}}
}

func outOfTheLoop(count: u64)
{
    var name = String.from("a")
    var text = ""
    for i in count
    {
        text = i == 1 ? name.toString() : "b"
    }

    name.clear()
    discard use(text)     // swc-expected-error {{strict_err_ended_view}}
}

func partOfAView()
{
    var name = String.from("abc")
    let text = name.toString()
    let part = text[1 to]
    name.clear()
    discard use(part)     // swc-expected-error {{strict_err_ended_view}}
}

// Right: a number copied out of a view shows nothing.
func copiedNumber()
{
    var name = String.from("a")
    let size = name.toString().count
    let byte = name.toString()[0]
    name.clear()
    discard size + byte
}

// Right: a copy owns its own bytes.
func copiedOwner()
{
    var name = String.from("a")
    let copy = name
    let text = copy.toString()
    name.clear()
    discard use(text)
}
