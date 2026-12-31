#global #[Swag.StrictSafety]
#global private

using Core, Viewers

// The shapes of one page remain bounded even for tiny repeated object payloads.
#[Swag.TestTag("stress")]
#test
{
    var shapes: String = "<draw:page draw:name='Shapes'>"
    for _ in 2049
    {
        shapes += "<draw:rect svg:x='0in' svg:y='0in' svg:width='1in' svg:height='1in'/>"
    }

    shapes += "</draw:page>"
    let path = odpTestPackage(shapes)
    defer discard catch File.delete(path)
    var error: Swag.Error
    discard catch Odp.load(path) into error
    Swag.require(error.value() is Errors.OverflowError)
}
