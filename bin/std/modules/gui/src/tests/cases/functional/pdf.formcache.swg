#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// Nested forms can grow the cache while the caller still reads its compressed content.
#test
{
    const ChildCount = 16
    const Child = "/Type /XObject /Subtype /Form /BBox [0 0 8 8]"
    const Outer = "/Type /XObject /Subtype /Form /BBox [0 0 8 8] /Filter /FlateDecode"
    const Marks = "0 0 2 2 re f"
    var zlib: Compress.ZLib
    let encoded = expect zlib.compress(cast(const [..] u8, Marks))
    let filtered = Format.toString("% /Filter /FlateDecode", Child)
    var objects: Array!{u8}
    var resources, content: String
    resources += "/XObject << /Outer 5 0 R"
    for i in ChildCount
    {
        let id = 6 + cast(u32, i)
        if i
        {
            addStreamObject(&objects, id, filtered.toString(), encoded.toSlice())
        }
        else
        {
            addStreamObject(&objects, id, Child, cast(const [..] u8, Marks))
        }
        resources.appendFormat(" /Child% % 0 R", i, id)
        content.appendFormat("/Child% Do ", i)
    }

    resources += " >>"
    content += "4 4 2 2 re f"
    let form = expect zlib.compress(cast(const [..] u8, content.toString()))
    addStreamObject(&objects, 5, Outer, form.toSlice())

    const Placements = "q 1 0 0 rg /Outer Do Q q 0 0 1 rg 1 0 0 1 8 0 cm /Outer Do Q"
    let bytes    = singlePagePdf(resources.toString(), cast(const [..] u8, Placements), objects.toSlice(), "[0 0 16 8]")
    let document = expect Document.decode(bytes.toSlice())
    var page     = document.pages[0]
    let raster   = expect page.render({})
    Swag.require(page.items.count == (ChildCount + 1) * 2)
    Swag.require(raster.pixelColor(4, 3) == Color.fromRgb(255, 0, 0))
    Swag.require(raster.pixelColor(12, 3) == Color.fromRgb(0, 0, 255))
}
