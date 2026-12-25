#global namespace Pdf

using Core, Core.Math

internal const InvalidCidFont = Swag.U64.Max
private const HexDigits       = "0123456789ABCDEF"

internal func appendHexByte(result: *String, byte: u8)
{
    deref result += HexDigits[byte >> 4]
    deref result += HexDigits[byte & 15]
}

private func appendCid(result: *String, code: u32)
{
    appendHexByte(result, cast(u8, code >> 8))
    appendHexByte(result, cast(u8, code & 255))
}

private func appendFontName(result: *String, name: string)
{
    deref result += '/'
    for byte in cast([..] const u8, name)
    {
        switch byte
        {
        case '#', '%', '/', '(', ')', '<', '>', '[', ']', '{', '}':
            deref result += '#'
            appendHexByte(result, byte)

        default:
            if byte <= 32 or byte >= 127
            {
                deref result += '#'
                appendHexByte(result, byte)
            }
            else
            {
                deref result += byte
            }
        }
    }
}

private func needsCompositeEncoding(text: string)->bool
{
    Utf8.visitRunes(text)
    {
        if windows1252Byte(c) < 0
        {
            return true
        }
    }

    return false
}

// Single-face quadratic SFNTs can use the standard or the older Apple signature.
internal func isSingleTrueTypeProgram(bytes: [..] const u8)->bool
{
    let signature = bytes[0 until 4]
    return Slice.equals(signature, [0_u8, 1, 0, 0]) or Slice.equals(signature, cast([..] const u8, "true"))
}

// Keep source codes only when the written font can reproduce their intended glyph addresses.
internal func cidFontSlot(page: *const Page, item: *const Item, fonts: *Array!{CidFontUse})->u64
    where fonts keeps page
    where ends fonts
{
    if item.fontIndex >= page.fonts.count or
       item.textCodes.isEmpty() or
       item.textCodes.count != item.textAdvances.count
    {
        return InvalidCidFont
    }

    let font = ref page.fonts[item.fontIndex]
    if not font.hasWritableCidProgram() or
       (not font.cidMap.isActive() and
        (not font.identityHorizontal or
         font.unicode.isEmpty() or
         not needsCompositeEncoding(item.text.toString())))
    {
        return InvalidCidFont
    }

    for existing, index in deref fonts where existing.resource == font
    {
        return index
    }

    fonts.add({resource: font})
    return fonts.count - 1
}

private func appendCidRunData!{Mapped: bool}(result: *String, item: *const Item, font: *const FontResource)
{
    deref result += "[<"
    for code, index in item.textCodes
    {
        var cid = code
        #static if Mapped
        {
            if code <= Swag.U8.Max
            {
                appendHexByte(result, cast(u8, code))
            }
            else
            {
                appendCid(result, code)
            }

            cid = font.cidMap.cid(code)
        }
        else
        {
            appendCid(result, code)
        }

        let natural = font.codeWidth(cid) * item.fontSize
        if index + 1 < item.textCodes.count and
           natural != item.textAdvances[index] and
           item.fontSize > 0
        {
            deref result += "> "
            appendPdfNumber(result, (natural - item.textAdvances[index]) * 1000 / item.fontSize)
            deref result += " <"
        }
    }

    deref result += ">] TJ\n"
}

internal func appendCidRun(result: *String, item: *const Item, font: *const FontResource)
{
    if font.cidMap.isActive()
    {
        appendCidRunData!{true}(result, item, font)
    }
    else
    {
        appendCidRunData!{false}(result, item, font)
    }
}

private func cidUnicodeMap(font: *const FontResource)->String fail
{
    var result: #returntype = """

        /CIDInit /ProcSet findresource begin
        12 dict begin
        begincmap
        /CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def
        /CMapName /SwagToUnicode def
        /CMapType 2 def
        1 begincodespacerange
        <0000> <FFFF>
        endcodespacerange

        """
    result += '\n'
    var chunk: String
    var count: u32
    for code, text in font.unicode where code <= 65535 and not text.isEmpty()
    {
        chunk += '<'
        appendCid(ref chunk, code)
        chunk += "> <"
        let bytes = #move try Text.encode(text.toString(), .Utf16Be)
        for byte in bytes
        {
            appendHexByte(ref chunk, byte)
        }

        chunk += ">\n"
        count += 1
        if count == 100
        {
            result += "100 beginbfchar\n"
            result += chunk
            result += "endbfchar\n"
            count  = 0
            chunk.clear()
        }
    }

    if count
    {
        result.appendFormat("% beginbfchar\n", count)
        result += chunk
        result += "endbfchar\n"
    }

    result += "endcmap\nCMapName currentdict /CMap defineresource pop\nend\nend\n"
    return result
}

private impl Writer
{
    mtd writeTrueTypeProgram(font: *const FontResource, nextObject: *u32)->u32 fail
    {
        if .shareFontPrograms
        {
            if let known = .fontPrograms.tryFind(font.programKey()) where Slice.equals(known.value.resource.programBytes(), font.programBytes())
            {
                return known.value.object
            }
        }

        let number = deref nextObject
        deref nextObject += 1
        let dictionary = Format.toString("/Length1 % /Filter /FlateDecode", font.programBytes().count)
        let retained   = font.programData.flate.toSlice()
        if retained.count
        {
            let borrow = .borrowStreams and retained.count >= MinBorrowedStreamSize
            .streamObject(number, retained, dictionary.toString(), borrow)
        }
        else
        {
            let bytes = #move try .zlib.compress(font.programBytes())
            .streamObject(number, bytes.toSlice(), dictionary.toString())
        }

        if .shareFontPrograms
        {
            .fontPrograms.add(font.programKey(), {number, font})
        }

        return number
    }

    mtd writeCidFont(font: *const FontResource, nextObject: *u32)->u32 fail
    {
        let program    = try .writeTrueTypeProgram(font, nextObject)
        let custom     = font.cidMap.source()
        let composite  = deref nextObject
        let descendant = composite + 1
        let descriptor = composite + 2
        let unicode    = not custom or custom.unicodePresent ? composite + 3 : 0_u32
        deref nextObject += unicode ? 4 : 3

        var encodedName: String
        appendFontName(ref encodedName, font.baseName.toString())
        if custom
        {
            let encoding = deref nextObject
            deref nextObject += 1
            var dictionary: String = "/Type /CMap /CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> /WMode 0"
            if custom.name.count
            {
                dictionary += " /CMapName "
                appendFontName(ref dictionary, custom.name.toString())
            }

            .streamObject(encoding, custom.encoding.toSlice(), dictionary.toString())
            var declaration = Format.toString("<< /Type /Font /Subtype /Type0 /BaseFont % /Encoding % 0 R /DescendantFonts [% 0 R]",
                                              encodedName,
                                              encoding,
                                              descendant)
            if unicode
            {
                declaration.appendFormat(" /ToUnicode % 0 R", unicode)
                .streamObject(unicode, custom.unicode.toSlice(), "")
            }

            declaration += " >>\n"
            .beginObject(composite)
            .append(declaration.toString())
            .endObject()
        }
        else
        {
            .beginObject(composite)
            .append(Format.toString("<< /Type /Font /Subtype /Type0 /BaseFont % /Encoding /Identity-H /DescendantFonts [% 0 R] /ToUnicode % 0 R >>\n",
                                    encodedName,
                                    descendant,
                                    unicode).toString())
            .endObject()
        }

        var mapping: String = "/Identity"
        if not font.identityGlyphs
        {
            let mapObject = deref nextObject
            deref nextObject += 1
            let count = Math.min(font.glyphIndices.count, 65536_u64)
            var map: Array!{u8}
            map.resize(count * 2)
            for index in count
            {
                let glyph = font.glyphIndices[index]
                map[index * 2]     = cast(u8, glyph >> 8)
                map[index * 2 + 1] = cast(u8, glyph & 255)
            }

            let packed = #move try .zlib.compress(map.toSlice())
            .streamObject(mapObject, packed.toSlice(), "/Filter /FlateDecode")
            mapping = Format.toString("% 0 R", mapObject)
        }

        var data = Format.toString("<< /Type /Font /Subtype /CIDFontType2 /BaseFont % /CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> /FontDescriptor % 0 R /CIDToGIDMap % /DW ",
                                   encodedName,
                                   descriptor,
                                   mapping)
        appendPdfNumber(ref data, font.defaultWidth * 1000)
        if not font.widths.isEmpty()
        {
            data += " /W ["
            var codes: Array!{u32}
            codes.reserve(font.widths.count)
            for code, _ in font.widths where code <= 65535
            {
                codes.add(code)
            }

            codes.sort(func(a, b: u32)->s32 => a < b ? -1 : (a > b ? 1 : 0))
            for code in codes
            {
                data.appendFormat("% [", code)
                appendPdfNumber(ref data, font.codeWidth(code) * 1000)
                data += "] "
            }

            data += ']'
        }

        data += " >>\n"
        .beginObject(descendant)
        .append(data.toString())
        .endObject()

        let metrics = ref font.cidDescriptor
        let bounds  = metrics.bounds
        .beginObject(descriptor)
        .append(Format.toString("<< /Type /FontDescriptor /FontName % /Flags % /FontBBox [% % % %] /Ascent % /Descent % /CapHeight % /ItalicAngle % /StemV % /FontFile2 % 0 R >>\n",
                                encodedName,
                                metrics.flags,
                                pdfNumber(bounds[0]),
                                pdfNumber(bounds[1]),
                                pdfNumber(bounds[2]),
                                pdfNumber(bounds[3]),
                                pdfNumber(metrics.ascent),
                                pdfNumber(metrics.descent),
                                pdfNumber(metrics.capHeight),
                                pdfNumber(metrics.italicAngle),
                                pdfNumber(metrics.stemV),
                                program).toString())
        .endObject()

        if not custom
        {
            let cmap       = #move try cidUnicodeMap(font)
            let packedCmap = #move try .zlib.compress(cast([..] const u8, cmap))
            .streamObject(unicode, packedCmap.toSlice(), "/Filter /FlateDecode")
        }

        return composite
    }
}
