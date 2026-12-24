#global #[Swag.StrictSafety]
#global private
using Core

// A closure trusts its parameters as a function does: who calls it shows that they are apart from what it captured.

func ownText()
{
    var name = String.from("a")
    let add  = func|ref name|(text: string) { name.append(text); }
    add(name.toString())     // swc-expected-error {{strict_err_shared_argument}}
}

// Right: a constant is apart.
func aConstant()
{
    var name = String.from("a")
    let add  = func|ref name|(text: string) { name.append(text); }
    add("b")
    add("c")
}

// Right: two locals are apart.
func anotherText()
{
    var name  = String.from("a")
    let other = String.from("b")
    let add   = func|ref name|(text: string) { name.append(text); }
    add(other.toString())
}
