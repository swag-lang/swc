#global if #command == Swag.CompilerCommand.Test

using Core, Core.Errors, Pixel, Pdf

private func sharedSymbolPdf(local, dictionary: [..] const u8, width, height: u32, imageFilters, wrapper: string, repeat = false)->Array!{u8}
{
    let properties = Format.toString("/Type /XObject /Subtype /Image /ColorSpace /DeviceGray /Width % /Height % /BitsPerComponent 1 %", width, height, imageFilters)
    var objects: Array!{u8}
    addStreamObject(ref objects, 5, properties.toString(), local)
    addStreamObject(ref objects, 6, wrapper, dictionary)
    if repeat
    {
        addStreamObject(ref objects, 7, properties.toString(), local)
    }

    let resources = repeat ? "/XObject << /A 5 0 R /B 7 0 R >>" : "/XObject << /A 5 0 R >>"
    var content   = Format.toString("q % 0 0 % 0 0 cm /A Do Q", width, height)
    if repeat
    {
        content += Format.toString(" q % 0 0 % % 0 cm /B Do Q", width, height, width)
    }

    let bounds = Format.toString("[0 0 % %]", repeat ? 2 * width : width, height)
    return singlePagePdf(resources, cast([..] const u8, content.toString()), objects.toSlice(), bounds.toString())
}

private func requireSharedImages(bytes: [..] const u8, width, height: s32, count, checksum: u32)
{
    let document = expect Document.decode(bytes)
    var images: u32
    for ref item in document.pages[0].items where item.kind == .Image
    {
        let image = unwrap item.imageValue()
        Swag.require(image.pixelFormat == .Gray8 and image.width == width and image.height == height)
        Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == checksum)
        images += 1
    }

    Swag.require(images == count)
}

// ISO 32000-1 clause 7.4.7 uses ASCIIHex for both the image and its shared dictionary.
#test
{
    const Page         = "00000001300001000000130000003400000042000000000000000040000000000002062000010000001e000000340000004200000000000000000200100000000231db51ce51ffac>"
    const Symbols      = "0000000000010000000032000003fffdff02fefefe00000001000000012ae225aea9a5a538b4d9999c5c8e56ef0f8727f2b53d4e37ef795cc5506dffac>"
    const ImageFilters = "/Filter [/ASCIIHexDecode /JBIG2Decode] /DecodeParms [null << /JBIG2Globals 6 0 R >>]"
    let bytes = sharedSymbolPdf(cast([..] const u8, Page), cast([..] const u8, Symbols), 52, 66, ImageFilters, "/Filter /ASCIIHexDecode")
    requireSharedImages(bytes.toSlice(), 52, 66, 1, 0x28733B95)
}

// The original PDF.js arithmetic dictionary is shared by two image objects, or wrapped in Flate.
#test
{
    const Page        = "AAAAADAAAQAAABMAAAGPAAABkAAAAAAAAAAAAQAAAAAAAgcgAQEAAAArAAABjwAAAZAAAAAAAAAAAAAMGAAAAAeI+tjUlghYdbTRE/ag23UBLPj/rA=="
    const Symbols     = "AAAAAQABAAAAARQAAAP//f8C/v7+AAAABwAAAAcng14wpVCQMEnukhk9NADFYTS06Y7+W15s9IHMv38tEi6nNYKmG2wEuthg5BQt65bvherzFZueHve0lV7spKJ8vR1w3WO1sxJyGJklY1t/kHoV56nvQN9TkKOOOSbAtuVPCdOWhocK/s+kR5wlyrxaUTJFZ6ryDCtw+Im9TdW48BeFJ7fKpFJ3YDxtCu1kJYbX6N12kyLeqZh5WIY+sQWHVoa+uI6MCo6jUcB7mrO+yTdjXccfIBdZl/sO+oT3PwgkIr/vN7Bjk4B56gdRBERPOPr/PP13qapkX2PZQJDTVP9Pdq7yaFq3VXbtpXeZW3WfnKgFprLA0niUYHByZVp//6w="
    const ImageFilter = "/Filter /JBIG2Decode /DecodeParms << /JBIG2Globals 6 0 R >>"
    let local  = expect Base64.decode(Page)
    var shared = expect Base64.decode(Symbols)
    let bytes  = sharedSymbolPdf(local.toSlice(), shared.toSlice(), 399, 400, ImageFilter, "", true)
    requireSharedImages(bytes.toSlice(), 399, 400, 2, 0x5B714D6C)

    var zlib: Compress.ZLib
    let packed  = expect zlib.compress(shared.toSlice())
    let wrapped = sharedSymbolPdf(local.toSlice(), packed.toSlice(), 399, 400, ImageFilter, "/Filter /FlateDecode")
    requireSharedImages(wrapped.toSlice(), 399, 400, 1, 0x5B714D6C)

    var error: Swag.Error
    let invalidFilter = sharedSymbolPdf(local.toSlice(), shared.toSlice(), 399, 400, ImageFilter, "/Filter /JBIG2Decode")
    discard catch Document.decode(invalidFilter.toSlice()) into error
    Swag.require(error.value() is UnsupportedFormatError)

    shared[6] = 1     // Shared segments belong to page zero.
    discard catch decodeJbig2Bitmap(local.toSlice(), 399, 400, shared.toSlice()) into error
    Swag.require(error.value() is InvalidFormatError)

    shared[6] = 0
    shared[3] = 0     // The dictionary must not reuse the local page-information number.
    discard catch decodeJbig2Bitmap(local.toSlice(), 399, 400, shared.toSlice()) into error
    Swag.require(error.value() is InvalidFormatError)
}
