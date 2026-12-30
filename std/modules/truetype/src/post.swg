#global #[Swag.StrictSafety, Swag.NeverLocks]

using Swag, Core

// Macintosh standard glyph order used by the TrueType `post` table. This is the
// 258-name sequence defined for `post` formats 1, 2, and 2.5; it is not the CFF
// StandardStrings SID order.
private const MacStandardGlyphNames: [258] string = [
    ".notdef", ".null", "nonmarkingreturn", "space", "exclam", "quotedbl", "numbersign", "dollar",
    "percent", "ampersand", "quotesingle", "parenleft", "parenright", "asterisk", "plus", "comma",
    "hyphen", "period", "slash", "zero", "one", "two", "three", "four",
    "five", "six", "seven", "eight", "nine", "colon", "semicolon", "less",
    "equal", "greater", "question", "at", "A", "B", "C", "D",
    "E", "F", "G", "H", "I", "J", "K", "L",
    "M", "N", "O", "P", "Q", "R", "S", "T",
    "U", "V", "W", "X", "Y", "Z", "bracketleft", "backslash",
    "bracketright", "asciicircum", "underscore", "grave", "a", "b", "c", "d",
    "e", "f", "g", "h", "i", "j", "k", "l",
    "m", "n", "o", "p", "q", "r", "s", "t",
    "u", "v", "w", "x", "y", "z", "braceleft", "bar",
    "braceright", "asciitilde", "Adieresis", "Aring", "Ccedilla", "Eacute", "Ntilde", "Odieresis",
    "Udieresis", "aacute", "agrave", "acircumflex", "adieresis", "atilde", "aring", "ccedilla",
    "eacute", "egrave", "ecircumflex", "edieresis", "iacute", "igrave", "icircumflex", "idieresis",
    "ntilde", "oacute", "ograve", "ocircumflex", "odieresis", "otilde", "uacute", "ugrave",
    "ucircumflex", "udieresis", "dagger", "degree", "cent", "sterling", "section", "bullet",
    "paragraph", "germandbls", "registered", "copyright", "trademark", "acute", "dieresis", "notequal",
    "AE", "Oslash", "infinity", "plusminus", "lessequal", "greaterequal", "yen", "mu",
    "partialdiff", "summation", "product", "pi", "integral", "ordfeminine", "ordmasculine", "Omega",
    "ae", "oslash", "questiondown", "exclamdown", "logicalnot", "radical", "florin", "approxequal",
    "Delta", "guillemotleft", "guillemotright", "ellipsis", "nonbreakingspace", "Agrave", "Atilde", "Otilde",
    "OE", "oe", "endash", "emdash", "quotedblleft", "quotedblright", "quoteleft", "quoteright",
    "divide", "lozenge", "ydieresis", "Ydieresis", "fraction", "currency", "guilsinglleft", "guilsinglright",
    "fi", "fl", "daggerdbl", "periodcentered", "quotesinglbase", "quotedblbase", "perthousand", "Acircumflex",
    "Ecircumflex", "Aacute", "Edieresis", "Egrave", "Iacute", "Icircumflex", "Idieresis", "Igrave",
    "Oacute", "Ocircumflex", "apple", "Ograve", "Uacute", "Ucircumflex", "Ugrave", "dotlessi",
    "circumflex", "tilde", "macron", "breve", "dotaccent", "ring", "cedilla", "hungarumlaut",
    "ogonek", "caron", "Lslash", "lslash", "Scaron", "scaron", "Zcaron", "zcaron",
    "brokenbar", "Eth", "eth", "Yacute", "yacute", "Thorn", "thorn", "minus",
    "multiply", "onesuperior", "twosuperior", "threesuperior", "onehalf", "onequarter", "threequarters", "franc",
    "Gbreve", "gbreve", "Idotaccent", "Scedilla", "scedilla", "Cacute", "cacute", "Ccaron",
    "ccaron", "dcroat"]

func standardPostGlyphName(index: u16)->string => MacStandardGlyphNames[index]

func packedPostGlyphName(names: *const GlyphNames, glyphIndex: u32)->maybe string
    where result from names
{
    let table     = names.table.view()
    let nameIndex = Math.readBigEndian!{u16}(names.indices.of(table), cast(u64, glyphIndex) * 2)
    if nameIndex < MacStandardGlyphNames.count
    {
        return MacStandardGlyphNames[nameIndex]
    }

    let offset = names.offsets[nameIndex - MacStandardGlyphNames.count]
    let length = table[offset]
    if not length
    {
        return null
    }

    return cast(maybe string, table[offset + 1 until offset + 1 + length])
}

func parsePostGlyphNames(table: FontTable, glyphCount, format: u32)->GlyphNames fail
{
    let postTable = table.view()
    var names: #returntype
    names.table      = table
    names.glyphCount = glyphCount
    if format == 0x00010000
    {
        if glyphCount > MacStandardGlyphNames.count
        {
            try fault(.InvalidPost)
        }

        for glyphIndex in glyphCount
        {
            names.standard.add(cast(u16, glyphIndex))
        }

        return names
    }

    if format == 0x00020000
    {
        let count = try readU16(postTable, 32)
        if count != glyphCount
        {
            try fault(.InvalidPost)
        }

        let indices = try getSlice(postTable, 34, cast(u64, count) * 2)
        if not count
        {
            return names
        }

        var maxCustomIndex = 257_u16
        var entry          = 0_u64
        var checked        = 0_u32
        #static if Math.nativeToBigEndian(1_u16) != 1
        {
            const SwapWords = cast(Math.Simd.U8x16, [1_u8, 0, 3, 2, 5, 4, 7, 6, 9, 8, 11, 10, 13, 12, 15, 14])
            let blocks  = count / 8
            var largest = Math.Simd.splat(maxCustomIndex)
            for _ in blocks
            {
                let words = cast #bit(Math.Simd.U16x8, Math.Simd.permute(Slice.loadAt!{Math.Simd.U8x16}(indices, entry), SwapWords))
                largest = Math.Simd.select(words > largest, words, largest)
                entry   += 16
            }

            maxCustomIndex = Math.Simd.maximum(largest)
            checked        = cast(u32, blocks) * 8
        }

        for _ in checked until count
        {
            maxCustomIndex = Math.max(maxCustomIndex, Math.readBigEndian!{u16}(indices, entry))
            entry += 2
        }

        let customCount  = cast(u64, maxCustomIndex) - 257
        let customOffset = 34 + cast(u64, count) * 2
        if customCount > postTable.count - customOffset
        {
            try fault(.InvalidPost)
        }

        if customCount
        {
            let offsets = names.offsets.emplaceInitSlice(customCount)
            var offset  = customOffset
            var checked = 0_u64

            const Consecutive = cast(Math.Simd.U32x4, [0_u32, 1, 2, 3])
            let batchEqualLengths = customCount >= 1024

            // Four Pascal strings fit within 1024 bytes, including their length bytes.
            while customCount - checked >= 4 and postTable.count - offset >= 1024
            {
                // Eight short names of the same length can be indexed without a chain
                // of dependent length reads. The remaining-byte check above bounds both paths.
                let length = postTable[offset]
                if batchEqualLengths and length <= 7 and customCount - checked >= 8
                {
                    let stride     = cast(u32, length) + 1
                    let next       = postTable[offset until offset + stride * 8]
                    let difference = (next[stride] ^ length) |
                                     (next[stride * 2] ^ length) |
                                     (next[stride * 3] ^ length) |
                                     (next[stride * 4] ^ length) |
                                     (next[stride * 5] ^ length) |
                                     (next[stride * 6] ^ length) |
                                     (next[stride * 7] ^ length)
                    if not difference
                    {
                        let positions = Consecutive * stride + cast(u32, offset)
                        Slice.storeAt(offsets, checked, positions)
                        Slice.storeAt(offsets, checked + 4, positions + stride * 4)
                        offset  += stride * 8
                        checked += 8
                        continue
                    }
                }

                for lane in 4_u32
                {
                    offsets[checked + lane] = cast(u32, offset)
                    offset += cast(u64, postTable[offset]) + 1
                }

                checked += 4
            }

            for index in checked until customCount
            {
                if offset >= postTable.count
                {
                    try fault(.BrokenFile)
                }

                let length = postTable[offset]
                if length >= postTable.count - offset
                {
                    try fault(.BrokenFile)
                }

                offsets[index] = cast(u32, offset)
                offset         += cast(u32, length) + 1
            }
        }

        names.indices = {34, indices.count}
        return names
    }

    if format == 0x00025000
    {
        let count = try readU16(postTable, 32)
        if count != glyphCount
        {
            try fault(.InvalidPost)
        }

        try assertRange(postTable, 34, count)
        names.standard.reserve(glyphCount)
        for glyphIndex in glyphCount
        {
            let offset    = cast(s8, try readU8(postTable, 34 + glyphIndex))
            let nameIndex = cast(s32, glyphIndex) + cast(s32, offset)
            if nameIndex < 0 or nameIndex >= MacStandardGlyphNames.count
            {
                try fault(.InvalidPost)
            }

            names.standard.add(cast(u16, nameIndex))
        }
    }

    return names
}
