#global #[Swag.StrictSafety]
#global private
using Core

// Right: calling an original closure only ends what that closure captured.

func theirOwn(isFirst: bool)
{
    var name  = String.from("a")
    var other = String.from("b")
    let text  = name.toString()
    let one   = func|ref name|() { name.clear() }
    let two   = func|ref other|() { other.clear() }
    var last  = two
    if isFirst
    {
        last = one
    }

    two()
    let count = text.count
    Swag.require(count == 1)
    Swag.require(other.isEmpty())
}

#test
{
    theirOwn(false)
    theirOwn(true)
}
