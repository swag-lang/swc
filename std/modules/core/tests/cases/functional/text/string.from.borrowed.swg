#global #[Swag.StrictSafety]
#global private

using Swag

#test
{
    var source = String.from("borrowed text that outlives its source")
    let copy   = String.from(source.toString())
    source.clear()
    Swag.require(copy.toString() == "borrowed text that outlives its source")
}
