#global if #command == Swag.CompilerCommand.Test

using Core, Core.Errors, Pixel, Pdf

// A direct arithmetic dictionary followed by a seven-instance text region from PDF.js bitmap-symbol.
#test
{
    const Encoded    = "AAAAADAAAQAAABMAAAGPAAABkAAAAAAAAAAAAQAAAAAAAQABAQAAARQAAAP//f8C/v7+AAAABwAAAAcng14wpVCQMEnukhk9NADFYTS06Y7+W15s9IHMv38tEi6nNYKmG2wEuthg5BQt65bvherzFZueHve0lV7spKJ8vR1w3WO1sxJyGJklY1t/kHoV56nvQN9TkKOOOSbAtuVPCdOWhocK/s+kR5wlyrxaUTJFZ6ryDCtw+Im9TdW48BeFJ7fKpFJ3YDxtCu1kJYbX6N12kyLeqZh5WIY+sQWHVoa+uI6MCo6jUcB7mrO+yTdjXccfIBdZl/sO+oT3PwgkIr/vN7Bjk4B56gdRBERPOPr/PP13qapkX2PZQJDTVP9Pdq7yaFq3VXbtpXeZW3WfnKgFprLA0niUYHByZVp//6wAAAACByABAQAAACsAAAGPAAABkAAAAAAAAAAAAAwYAAAAB4j62NSWCFh1tNET9qDbdQEs+P+s"
    const Properties = "/Type /XObject /Subtype /Image /ColorSpace /DeviceGray /Width 399 /Height 400 /BitsPerComponent 1 /Filter /JBIG2Decode"
    const Resources  = "/XObject << /Im 5 0 R >>"
    const Content    = "q 399 0 0 400 0 0 cm /Im Do Q"
    var bytes = expect Base64.decode(Encoded)

    var objects: Array!{u8}
    addStreamObject(ref objects, 5, Properties, bytes.toSlice())
    let pdf      = singlePagePdf(Resources, cast([..] const u8, Content), objects.toSlice(), "[0 0 399 400]")
    let document = expect Document.decode(pdf.toSlice())
    let image    = unwrap onlyItem(document.pages[0], .Image).imageValue()
    Swag.require(image.pixelFormat == .Gray8 and image.width == 399 and image.height == 400)
    Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == 0x5B714D6C)

    var error: Swag.Error
    var budget = 1_u64
    discard catch Jbig2.decodeSymbolDictionary(bytes.toSlice()[41 until 317], ref budget) into error
    Swag.require(error.value() is UnsupportedFormatError and budget == 1)

    bytes[323] = 0     // Refer to the page-information segment, which does not define symbols.
    discard catch decodeJbig2Bitmap(bytes.toSlice(), 399, 400) into error
    Swag.require(error.value() is InvalidFormatError)
}
