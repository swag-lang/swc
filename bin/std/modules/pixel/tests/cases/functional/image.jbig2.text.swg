#global private

using Core, Core.Errors

// PDF.js jbig2_symbol_offset has a template 2 dictionary and a bottom-left text region.
// Compare the packed result with the native PDFium image samples, including every row tail.
#test
{
    const Dictionary = "CAAC/wAAAAgAAAAIOkg3iqy0BjDgkep75WQd/m2/8EWNvdsgkc5tcHTm85FPbi9ou+AvbOtrheIo0lRTEh6R0c5KRCGBPNKLnUP/KtAYszHJwfNPX7s3X2A3ou+KuVPcNBv/rA=="
    const Region     = "AAQAAAAJ6NCe+drwh3BhxTn6v/+s"
    const Expected   = "D/P+B/wH6B8AAf/P/h48f/AAgIEAQAgYIIABCEICBBBCEACAgIBAEAhAQAEIQgICIEIQAICAgEAQAEAgAQhCAAIgQhAAgICAQCAAACABCEIQAUBCEACAgQBAIAAAIAAIAhAAgAIAAID+AEAgAABAAAgD8ACAAgAAgIGAQCAAAYAACAIQAUACAMCAgEBAIPwGAAAIAhACIAIAgICAQEAgCAgAAAgCAQIgAgCAgIBAQDAIEAAACAIBBBACAICAgEBAEAggAAAIAgEICAIAQQCAgEAIGEAgAAgCAQgIAgA+A/8H/Afgf+AAPg//Hh4PgA=="
    const Width      = 132_u32
    const Height     = 14_u32

    var dictionary = expect Base64.decode(Dictionary)
    var region     = expect Base64.decode(Region)
    let expected   = expect Base64.decode(Expected)
    var budget     = 10_000_u64
    let symbols    = expect Jbig2.decodeSymbolDictionary(dictionary.toSlice(), ref budget)
    let pixels     = expect Jbig2.decodeArithmeticTextRegion(region.toSlice(), Width, Height, symbols.toSlice(), ref budget)
    Swag.require(symbols.count == 8)
    Swag.require(Slice.equals(pixels.toSlice(), expected.toSlice()))

    let available = budget
    var error: Swag.Error
    for unsupported in [0x0002_u16, 0x0200, 0x8000]
    {
        let flags = 0x0800_u16 | unsupported
        dictionary[0] = cast(u8, flags >> 8)
        dictionary[1] = cast(u8, flags & 255)
        discard catch Jbig2.decodeSymbolDictionary(dictionary.toSlice(), ref budget) into error
        Swag.require(error.value() is UnsupportedFormatError and budget == available)
    }

    for unsupported in [0x01_u8, 0x02, 0x20, 0x40]
    {
        region[1] = 0x04_u8 | unsupported
        discard catch Jbig2.decodeArithmeticTextRegion(region.toSlice(), Width, Height, symbols.toSlice(), ref budget) into error
        Swag.require(error.value() is UnsupportedFormatError and budget == available)
    }
}

// A raw collective bitmap respects the pixel budget, and a truncated export run fails.
#test
{
    const Dictionary = "AAEAAAABAAAAAefL8ABwiIj4iIiIAEA="
    let bytes   = expect Base64.decode(Dictionary)
    var budget  = 35_u64
    let symbols = expect Jbig2.decodeSymbolDictionary(bytes.toSlice(), ref budget)
    Swag.require(symbols.count == 1 and budget == 0)
    Swag.require(symbols[0].width == 5 and symbols[0].height == 7)
    Swag.require(Slice.equals(symbols[0].samples.toSlice(), [0x70_u8, 0x88, 0x88, 0xF8, 0x88, 0x88, 0x88]))

    var outcome: Swag.Error
    budget = 34
    discard catch Jbig2.decodeSymbolDictionary(bytes.toSlice(), ref budget) into outcome
    Swag.require(outcome.value() is UnsupportedFormatError and budget == 34)

    budget = 35
    discard catch Jbig2.decodeSymbolDictionary(bytes.toSlice()[until bytes.count - 1], ref budget) into outcome
    Swag.require(outcome.value() is InvalidFormatError and budget == 35)
}
