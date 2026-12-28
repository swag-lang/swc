#global private

using Core, Viewers

// Custom shapes, routed connectors, curves, open lines and circle sections are drawn from their saved geometry
// (`odg/outlines/shapes.fodg`, written by LibreOffice 24.2). Only what has no geometry, or a sheared frame, is marked.
#test
{
    let deck  = expect Odg.load(scopeTestFixturePath("odg/outlines/shapes.fodg"))
    let slide = ref deck.slides[0]
    Swag.require(slide.shapes.count == 31 and slide.usesFittedCanvas())
    var marked = 0_u64
    for ref shape in slide.shapes
    {
        Swag.require(shape.positioned)
        if shape.unsupported
        {
            marked += 1
        }
    }

    Swag.require(marked and marked <= 3 and slide.simplified, Format.toString("% marked", marked))
}

// A formula cannot ask for more than a bounded amount of work or stack: long runs of signs are read, and deep nesting,
// equations that need themselves and unknown names fail.
#test
{
    func outlined(formula: string)->bool
    {
        var source = String.from("<draw:enhanced-geometry svg:viewBox=\"0 0 10 10\" draw:enhanced-path=\"M ?f0 0 L 10 10 0 10 Z N\"><draw:equation draw:name=\"f0\" draw:formula=\"")
        source += formula
        source += "\"/></draw:enhanced-geometry>"
        var geometry = catch Odp.EnhancedGeometry.read(source) orelse Odp.EnhancedGeometry{}
        var pen: Odp.OutlinePen
        let outline  = catch geometry.outline({100, 100}, ref pen) orelse Odp.Outline{}
        return not outline.parts.isEmpty()
    }

    func repeated(text: string, count: u64, tail: string)->String
    {
        var result: String
        for _ in count
        {
            result += text
        }

        result += tail
        return result
    }

    Swag.require(outlined("min(3,4)+1"))
    Swag.require(outlined(repeated("-", 500_000, "1")))
    Swag.require(outlined(repeated("+", 500_000, "1")))
    Swag.require(not outlined(repeated("(", 500_000, "1")))
    Swag.require(not outlined("?f0 + 1"))
    Swag.require(not outlined("unknown"))
}
