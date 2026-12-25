#global #[Swag.StrictSafety]
#global private
using Core

// Right code that is refused: a variable that can have one of two closures joins what the two captured, so that the end of `other`
// counts as the end of `name` also for who calls the second closure alone. The program must be accepted.

func theirOwn(isFirst: bool)
{
    var name  = String.from("a")
    var other = String.from("b")
    let text  = name.toString()
    let one   = func|ref name|() { name.clear(); }
    let two   = func|ref other|() { other.clear(); }
    var last  = two
    if isFirst
    {
        last = one
    }

    two()
    discard text.count
}
