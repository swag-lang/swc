#global if #command == Swag.CompilerCommand.Test

using Core, Pdf

// A fill can close its terminal line with h alone. Strokes and clips retain their segments.
#test
{
    const Content = """
        10 10 m 60 10 l 30 55 l h f
        80 10 m 130 10 l 100 55 l h S
        q 25 25 m 100 25 l 35 75 l h W* n
        20 20 m 110 20 l 65 80 l h f*
        Q
        """
    let input    = singlePagePdf("", cast([..] const u8, Content), [])
    let document = #move expect Document.decode(input.toSlice())
    let bytes    = #move expect document.encode()
    var parser   = PdfParser{bytes: bytes.toSlice()}
    var metadata: Metadata
    var pages:    Array!{PageSource}
    expect indexDocument(ref parser, ref metadata, ref pages)
    Swag.require(pages.count == 1)

    let contents = parser.dict(pages[0].objectId, "Contents")
    let decoded  = #move expect parser.decodeStream(contents)
    let marks    = cast(string, decoded.toSlice())
    Swag.require(Utf8.indexOf(marks, "10 10 m\n60 10 l\n30 55 l\nh\n") != Swag.U64.Max)
    Swag.require(Utf8.indexOf(marks, "80 10 m\n130 10 l\n100 55 l\n80 10 l\nh\n") != Swag.U64.Max)
    Swag.require(Utf8.indexOf(marks, "25 25 m\n100 25 l\n35 75 l\n25 25 l\nh\nW* n\n") != Swag.U64.Max)
    Swag.require(Utf8.indexOf(marks, "20 20 m\n110 20 l\n65 80 l\nh\n") != Swag.U64.Max)
}
