#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// Nested forms can grow the cache while the caller still reads its compressed content.
#test
{
    const ChildCount = 16
    const Child      = "/Type /XObject /Subtype /Form /BBox [0 0 8 8]"
    const Outer      = "/Type /XObject /Subtype /Form /BBox [0 0 8 8] /Filter /FlateDecode"
    const Marks      = "0 0 2 2 re f"
    var zlib:    Compress.ZLib
    let encoded  = expect zlib.compress(cast([..] const u8, Marks))
    let filtered = Format.toString("% /Filter /FlateDecode", Child)
    var objects: Array!{u8}
    var resources, content: String
    resources += "/XObject << /Outer 5 0 R"
    for i in ChildCount
    {
        let id = 6 + cast(u32, i)
        if i
        {
            addStreamObject(ref objects, id, filtered.toString(), encoded.toSlice())
        }
        else
        {
            addStreamObject(ref objects, id, Child, cast([..] const u8, Marks))
        }

        resources.appendFormat(" /Child% % 0 R", i, id)
        content.appendFormat("/Child% Do ", i)
    }

    resources += " >>"
    content   += "4 4 2 2 re f"
    let form = expect zlib.compress(cast([..] const u8, content.toString()))
    addStreamObject(ref objects, 5, Outer, form.toSlice())

    const Placements = "q 1 0 0 rg /Outer Do Q q 0 0 1 rg 1 0 0 1 8 0 cm /Outer Do Q"
    let bytes    = singlePagePdf(resources.toString(), cast([..] const u8, Placements), objects.toSlice(), "[0 0 16 8]")
    let document = expect Document.decode(bytes.toSlice())
    var page     = document.pages[0]
    let raster   = expect page.render({})
    Swag.require(page.items.count == (ChildCount + 1) * 2)
    Swag.require(raster.pixelColor(4, 3) == Color.fromRgb(255, 0, 0))
    Swag.require(raster.pixelColor(12, 3) == Color.fromRgb(0, 0, 255))
}

// Repeated numeric forms use the caller's color and transform on every visit.
#test
{
    const Form    = "/Type /XObject /Subtype /Form /BBox [0 0 42 32] /Matrix [1 0 0 1 1 2]"
    const Shape   = """
        q 0 0 30 24 re W n
        BX 9 extension EX
        2.5 3 35 26 re f
        Q
        """
    const Dash    = "[3 2] 0 d 2 w 1 4 m 38 26 l S"
    const Content = """
        q 1 0 0 rg /A Do Q
        q 0 0 1 rg 1 0 0 1 50 0 cm /B Do Q
        q 0 1 0 rg 1 0 0 1 100 0 cm /C Do Q
        q 1 0 0 1 145 0 cm /D Do Q
        q 1 0 0 1 145 40 cm /D Do Q
        """
    var objects: Array!{u8}
    for id in 5 until 8
    {
        addStreamObject(ref objects, id, Form, cast([..] const u8, Shape))
    }

    addStreamObject(ref objects, 8, Form, cast([..] const u8, Dash))

    var rendered: [2] Image
    for i in rendered.count
    {
        let resources = i == 0 ? "/XObject << /A 5 0 R /B 6 0 R /C 7 0 R /D 8 0 R >>" :
                        "/XObject << /A 5 0 R /B 5 0 R /C 5 0 R /D 8 0 R >>"
        let bytes    = singlePagePdf(resources, cast([..] const u8, Content), objects.toSlice())
        let document = expect Document.decode(bytes.toSlice())
        var page     = document.pages[0]
        Swag.require(page.items.count == 5)
        Swag.require(page.items[0].fillColor == Color.fromRgb(255, 0, 0))
        Swag.require(page.items[1].fillColor == Color.fromRgb(0, 0, 255))
        Swag.require(page.items[2].fillColor == Color.fromRgb(0, 255, 0))
        rendered[i] = expect page.render({scale: 1})
    }

    Swag.require(Slice.equals(rendered[0].pixels.toSlice(), rendered[1].pixels.toSlice()))
}

// The same Reader continues validating numeric operators after a failed visit.
#test
{
    const Form = "/Type /XObject /Subtype /Form /BBox [0 0 40 30]"
    var objects: Array!{u8}
    addStreamObject(ref objects, 5, Form, cast([..] const u8, "-1 w 0 0 30 20 re S"))
    let bytes    = singlePagePdf("/XObject << /A 5 0 R >>", cast([..] const u8, "/A Do"), objects.toSlice())
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("pdf-form-syntax-%{X016}.pdf", Guid64.random()).toString())
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, bytes.toSlice())

    var reader = expect Reader.open(fileName)
    for 2
    {
        var error: Swag.Error
        catch { discard try reader.loadPage(0) } into error
        Swag.require(error.value() is Errors.InvalidFormatError)
    }
}
