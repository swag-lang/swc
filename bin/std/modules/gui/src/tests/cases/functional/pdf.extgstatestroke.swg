#global if #command == Swag.CompilerCommand.Test

using Core, Pixel, Pdf

// A partial graphics state keeps the other stroke attributes in effect.
#test
{
    var objects: Array!{u8}
    addObject(ref objects, 5, "<< /Type /ExtGState /LC 2 /LJ 1 /ML 3 /D [[3 1 4] -2] >>")
    addObject(ref objects, 6, "<< /Type /ExtGState /LC 1 /D [[] 0] >>")
    addObject(ref objects, 7, "<< /Type /ExtGState /LC 3 /LJ 9 /ML -5 /D [[0 0] 0] >>")
    let resources = "/ExtGState << /Shape 5 0 R /ResetDash 6 0 R /Malformed 7 0 R >>"
    let content   = "/Shape gs q /Malformed gs 5 5 m 16 15 l 30 5 l S Q /ResetDash gs 5 25 m 16 35 l 30 25 l S"
    let bytes     = singlePagePdf(resources, cast([..] const u8, content), objects.toSlice())
    let document  = expect Document.decode(bytes.toSlice())
    let saved     = expect document.encode()
    let reopened  = expect Document.decode(saved.toSlice())
    for source in [ref document, ref reopened]
    {
        let page = ref source.pages[0]
        Swag.require(page.items.count == 2)
        let drawn = page.items[0].pathStrokeStyle()
        Swag.require(drawn.cap == .Square and drawn.join == .Round and drawn.miterLimit == 3)
        Swag.require(Slice.equals(drawn.dashPattern.toSlice(), [3.0_f32, 1, 4, 3, 1, 4]) and drawn.dashPhase == -2)
        let reset = page.items[1].pathStrokeStyle()
        Swag.require(reset.cap == .Round and reset.join == .Round and reset.miterLimit == 3)
        Swag.require(reset.dashPattern.isEmpty() and reset.dashPhase == 0)
    }
}
