#global namespace Pdf

using Core, Core.Errors, Pixel

private func imageCodecForFilter(filter: string)->string
{
    switch filter
    {
    case "DCTDecode": return "DCTDecode"
    case "DCT":       return "DCT"
    case "JPXDecode": return "JPXDecode"
    default:          return ""
    }
}

private func pdfRc4(input: [..] const u8, key: [..] const u8)->Array!{u8}
{
    Swag.assert(key.count, "PDF RC4 key must not be empty")
    var state: [256] u8
    for i in state.count
    {
        state[i] = cast(u8, i)
    }

    var j: u32
    for i in cast(u32, state.count)
    {
        j = (j + state[i] + key[i % key.count]) & 255
        let swap = state[i]
        state[i] = state[j]
        state[j] = swap
    }

    var result: #returntype
    result.resize(input.count)
    var i: u32
    j = 0
    for offset in input.count
    {
        i = (i + 1) & 255
        j = (j + state[i]) & 255
        let swap = state[i]
        state[i]       = state[j]
        state[j]       = swap
        result[offset] = input[offset] ^ state[(cast(u32, state[i]) + cast(u32, state[j])) & 255]
    }

    return result
}

private struct PageFlateChunk
{
    input:  [..] const u8 = []
    output: Array!{u8}
}

private impl PageFlateChunk
{
    mtd inflate() fail
    {
        var zlib: Compress.ZLib
        .output = #move try zlib.decompress(.input, maxOutputSize: 4 * 1024 * 1024)
    }
}

private enum StreamFilter
{
    Unknown
    Image
    Flate
    Lzw
    AsciiHex
    Ascii85
    RunLength
    CcittFax
    Jbig2
    Crypt
}

private func streamFilterCode(name: string)->StreamFilter
{
    switch name
    {
    case "FlateDecode", "Fl":     return .Flate
    case "LZWDecode", "LZW":      return .Lzw
    case "ASCIIHexDecode", "AHx": return .AsciiHex
    case "ASCII85Decode", "A85":  return .Ascii85
    case "RunLengthDecode", "RL": return .RunLength
    case "CCITTFaxDecode", "CCF": return .CcittFax
    case "JBIG2Decode":           return .Jbig2
    case "Crypt":                 return .Crypt
    default:                      return imageCodecForFilter(name).count ? .Image : .Unknown
    }
}

// TIFF prediction works on samples, including those packed together in a byte.
private func restorePackedTiffRow!{Bits: u64}(row: [*] u8, components, samples: u64)
{
    const Mask = cast(u8, (1 << Bits) - 1)
    for i in components until samples
    {
        let target   = i * Bits
        let previous = (i - components) * Bits
        let shift    = 8 - Bits - (target & 7)
        let before   = 8 - Bits - (previous & 7)
        let delta    = (row[target / 8] >> shift) & Mask
        let left     = (row[previous / 8] >> before) & Mask
        let value    = (delta + left) & Mask
        row[target / 8] = (row[target / 8] & ~(Mask << shift)) | (value << shift)
    }
}

// Compacts PNG rows with None or Up filters. Check every tag before overwriting the input.
private func restorePdfUpInPlace(data: *Array!{u8}, rowBytes: u64)->bool
{
    using Math.Simd
    let stride = rowBytes + 1
    let rows   = data.count / stride
    let buffer = data.storage()
    for row in rows
    {
        let filter = buffer[row * stride]
        if filter != 0 and filter != 2
        {
            return false
        }
    }

    for row in rows
    {
        let input  = buffer + row * stride
        let target = buffer + row * rowBytes
        let source = input + 1
        if not row or input[0] == 0
        {
            Memory.copyOverlapping(target, source, rowBytes)
            continue
        }

        let previous = target - rowBytes
        var offset: u64
        while rowBytes - offset >= 16
        {
            let restored = load(source + offset) + load(previous + offset)
            store(target + offset, restored)
            offset += 16
        }

        for byte in offset until rowBytes
        {
            target[byte] = source[byte] + #wrap previous[byte]
        }
    }

    data.count = rows * rowBytes
    return true
}

private func restoreTiffPredictor(data: [..] u8, rowBytes, components, samples, depth: u64)
{
    for y in data.count / rowBytes
    {
        let row = data.buffer + y * rowBytes
        switch depth
        {
        case 1:
            restorePackedTiffRow!{1}(row, components, samples)

        case 2:
            restorePackedTiffRow!{2}(row, components, samples)

        case 4:
            restorePackedTiffRow!{4}(row, components, samples)

        case 8:
            Swag.require(Pixel.PackedPixel.restoreHorizontalDeltasInPlace(Swag.makeSlice(row, rowBytes), components))

        case 16:
            let words = cast([*] u16, row)
            for i in components until samples
            {
                let left  = Math.bigEndianToNative(words[i - components])
                let value = Math.bigEndianToNative(words[i]) + #wrap left
                words[i] = Math.nativeToBigEndian(value)
            }
        }
    }
}

impl PdfParser
{
    // Initializes the standard handler from the user credential or the key for the same snapshot.
    mtd initializeEncryption(password: [..] const u8, authenticated: maybe *const ReaderAuthentication) fail
        where ends .nodes
    {
        if not .isEncrypted
        {
            return
        }

        if authenticated
        {
            .encryptionRevision  = authenticated.encryptionRevision
            .encryptionKey       = authenticated.encryptionKey
            .encryptionKeyLength = authenticated.encryptionKeyLength
            .encryptionMethod    = authenticated.encryptionMethod
            .stringEncryption    = authenticated.stringEncryption
            .encryptMetadata     = authenticated.encryptMetadata
            .isUnlocked          = true
            return
        }

        let dictionary = .resolve(.trailerEncrypt)
        let revision   = .integer(.dict(dictionary, "R"), 0)
        let version    = .integer(.dict(dictionary, "V"), 0)
        if dictionary == InvalidNode or
           .name(.dict(dictionary, "Filter")) != "Standard" or
           revision < 2 or
           revision > 6 or
           version < 1 or
           version > 5 or
           (revision >= 5) != (version == 5)
        {
            fail UnsupportedFormatError{"PDF encryption method is not supported"}
        }

        .encryptionRevision = revision
        .encryptMetadata    = .boolean(.dict(dictionary, "EncryptMetadata"), true)
        var method       = "V2"
        var stringMethod = "V2"
        if version >= 4
        {
            let filters      = .dict(dictionary, "CF")
            let streamFilter = .name(.dict(dictionary, "StmF"))
            let filter       = .dict(filters, streamFilter)
            method = .name(.dict(filter, "CFM"))
            if streamFilter != "StdCF" or
               (version == 4 and method != "V2" and method != "AESV2") or
               (version == 5 and method != "AESV3")
            {
                fail UnsupportedFormatError{"PDF crypt filter is not supported"}
            }

            let stringId     = .dict(dictionary, "StrF")
            let stringFilter = .name(stringId)
            if stringId == InvalidNode or stringFilter == "Identity"
            {
                stringMethod = "Identity"
            }
            else
            {
                let entry  = .dict(filters, stringFilter)
                let cipher = .dict(entry, "CFM")
                stringMethod = .name(cipher)
                if entry != InvalidNode and (cipher == InvalidNode or stringMethod == "None")
                {
                    stringMethod = "Identity"
                }
            }
        }

        .encryptionMethod = String.from(method)
        if version == 5
        {
            if stringMethod != "AESV3" and stringMethod != "Identity"
            {
                fail UnsupportedFormatError{"PDF string crypt filter is not supported"}
            }

            try .initializeAes256(dictionary, password)
            .stringEncryption = stringMethod
            .isUnlocked       = true
            return
        }

        try .initializeLegacyEncryption(dictionary, password)
        if stringMethod != "AESV2" or .encryptionKeyLength == 16
        {
            .stringEncryption = stringMethod
        }

        .isUnlocked = true
    }

    mtd encryptionPermissionMask(dictionary: u32)->u32 fail
        where ends .nodes
    {
        // Some writers serialize the same 32-bit mask as an unsigned decimal integer.
        let value = .integer(.dict(dictionary, "P"))
        if value < Swag.S32.Min or value > Swag.U32.Max
        {
            fail InvalidFormatError{"PDF encryption permission mask is outside the 32-bit range"}
        }

        return cast #wrap (u32, value)
    }

    private mtd initializeLegacyEncryption(dictionary: u32, password: [..] const u8) fail
    {
        let revision = .encryptionRevision
        let ownerId  = .dict(dictionary, "O")
        let userId   = .dict(dictionary, "U")
        let ids      = .resolve(.trailerId)
        if ownerId == InvalidNode or
           userId == InvalidNode or
           ids == InvalidNode or
           .nodes[ids].kind != .Array or
           not .nodes[ids].values.count
        {
            fail InvalidFormatError{"PDF encryption parameters are incomplete"}
        }

        let owner     = .nodes[ownerId].text.toSlice()
        let user      = .nodes[userId].text.toSlice()
        let id        = .stringValue(.nodes[ids].values[0])
        let keyLength = revision == 2 ? 5_u64 : cast(u64, Math.min(.integer(.dict(dictionary, "Length"), 128) / 8, 16))
        if owner.count != 32 or user.count < (revision == 2 ? 32 : 16) or keyLength < 5
        {
            fail InvalidFormatError{"PDF encryption parameters are malformed"}
        }

        if .encryptionMethod == "AESV2" and keyLength != 16
        {
            fail UnsupportedFormatError{"PDF AESV2 key length is not supported"}
        }

        const PasswordPadding = [0x28_u8, 0xBF, 0x4E, 0x5E, 0x4E, 0x75, 0x8A, 0x41,
                                 0x64, 0x00, 0x4E, 0x56, 0xFF, 0xFA, 0x01, 0x08,
                                 0x2E, 0x2E, 0x00, 0xB6, 0xD0, 0x68, 0x3E, 0x80,
                                 0x2F, 0x0C, 0xA9, 0xFE, 0x64, 0x53, 0x69, 0x7A]
        var padded = PasswordPadding
        defer Crypto.secureClear(padded)
        var used:   u64
        var offset: u64
        while offset < password.count and used < padded.count
        {
            let {c, eat} = Utf8.decodeRune(password[offset until])

            // Legacy handlers use PDFDocEncoding before the 32-byte padding step.
            var encoded = -1
            if c >= ' ' and c < 0x7F
            {
                encoded = cast(s32, c)
            }
            else if c != Utf8.RuneError
            {
                for byte in 256 where pdfDocRune(cast(u8, byte)) == c
                {
                    encoded = cast(s32, byte)
                    break
                }
            }

            if encoded < 0
            {
                fail PasswordError{"PDF password cannot be represented in PDFDocEncoding", rejected: true}
            }

            padded[used] = cast(u8, encoded)
            used         += 1
            offset       += eat
        }

        for i in used until padded.count
        {
            padded[i] = PasswordPadding[i - used]
        }

        var fileKeyInput: Array!{u8}
        fileKeyInput.reserve(padded.count + owner.count + 8 + id.count)
        defer Crypto.secureClear(fileKeyInput.toSlice())
        fileKeyInput.add(padded)
        fileKeyInput.add(owner)
        let permission = try .encryptionPermissionMask(dictionary)
        for i in 4
        {
            fileKeyInput.add(cast(u8, (permission >> (i * 8)) & 0xFF))
        }

        fileKeyInput.add(cast([..] const u8, id))
        if revision == 4 and not .encryptMetadata
        {
            fileKeyInput.add([0xFF_u8, 0xFF, 0xFF, 0xFF])
        }

        var digest = Hash.Md5.compute(fileKeyInput.toSlice())
        defer Crypto.secureClear(digest)
        if revision >= 3
        {
            for _ in 50
            {
                digest = Hash.Md5.compute(Swag.makeSlice(ref digest[0], keyLength))
            }
        }

        .encryptionKeyLength = keyLength
        for i in keyLength
        {
            .encryptionKey[i] = digest[i]
        }

        var validationInput: Array!{u8}
        validationInput.add(PasswordPadding)
        if revision >= 3
        {
            validationInput.add(cast([..] const u8, id))
        }

        var validationBytes: Array!{u8}
        if revision == 2
        {
            validationBytes = #move pdfRc4(PasswordPadding, Swag.makeSlice(ref .encryptionKey[0], keyLength))
        }
        else
        {
            let validation = Hash.Md5.compute(validationInput.toSlice())
            validationBytes = #move pdfRc4(Swag.makeSlice(ref validation[0], validation.count),
                                           Swag.makeSlice(ref .encryptionKey[0], keyLength))
            for round in 1 until 20
            {
                var roundKey: [16] u8
                for i in keyLength
                {
                    roundKey[i] = .encryptionKey[i] ^ cast(u8, round)
                }

                validationBytes = #move pdfRc4(validationBytes.toSlice(), Swag.makeSlice(ref roundKey[0], keyLength))
            }
        }

        let checkLength = revision == 2 ? 32_u64 : 16_u64
        if validationBytes.count < checkLength
        {
            fail InvalidFormatError{"PDF password validation data is truncated"}
        }

        var difference: u8
        for i in checkLength
        {
            difference |= validationBytes[i] ^ user[i]
        }

        if difference
        {
            fail passwordError(password.count != 0)
        }
    }

    mtd opDrop()
    {
        Crypto.secureClear(.encryptionKey)
    }

    // Decrypts one stream payload with the key required by the standard handler.
    mtd decryptStream(nodeId: u32)->Array!{u8} fail
        => try .decryptObjectBytes(nodeId, .nodes[nodeId].stream, .encryptionMethod.toString())

    // Uses the relevant crypt filter for a stream or a literal string.
    mtd decryptObjectBytes(nodeId: u32, source: [..] const u8, method: string)->Array!{u8} fail
    {
        if method == "AESV3"
        {
            return try decryptPaddedPdfAes(source, .encryptionKey)
        }

        var objectKeyInput: Array!{u8}
        objectKeyInput.reserve(25)
        defer Crypto.secureClear(objectKeyInput.toSlice())
        objectKeyInput.add(Swag.makeSlice(ref .encryptionKey[0], .encryptionKeyLength))
        let number     = .nodes[nodeId].objectNumber
        let generation = .nodes[nodeId].objectGeneration
        for i in 3
        {
            objectKeyInput.add(Math.byteAt(number, i))
        }

        objectKeyInput.add(Math.byteAt(generation, 0))
        objectKeyInput.add(Math.byteAt(generation, 1))
        if method == "AESV2"
        {
            objectKeyInput.add("sAlT")
        }

        var objectDigest = Hash.Md5.compute(objectKeyInput.toSlice())
        defer Crypto.secureClear(objectDigest)
        let objectKeyLength = Math.min(.encryptionKeyLength + 5, 16)
        let objectKey       = Swag.makeSlice(ref objectDigest[0], objectKeyLength)
        if method == "V2"
        {
            return pdfRc4(source, objectKey)
        }

        return try decryptPaddedPdfAes(source, objectKey)
    }
}

private func decryptPaddedPdfAes(source, key: [..] const u8)->Array!{u8} fail
{
    if source.count < 32 or (source.count - 16) % 16
    {
        fail InvalidFormatError{"encrypted PDF stream has an invalid AES length"}
    }

    var aes = try Crypto.Aes.create(key)
    var result: #returntype
    result.reserve(source.count - 16)
    var previous: [16] u8
    Memory.copy(ref previous[0], source.buffer, 16)
    var ciphertext: [16] u8
    var plaintext:  [16] u8
    var offset = 16_u64
    while offset < source.count
    {
        Memory.copy(ref ciphertext[0], source.buffer + offset, 16)
        try aes.decryptBlock(ciphertext, plaintext)
        for i in 16
        {
            result.add(plaintext[i] ^ previous[i])
        }

        previous = ciphertext
        offset   += 16
    }

    let padding = cast(u64, result.back())
    if not padding or padding > 16 or padding > result.count
    {
        fail InvalidFormatError{"encrypted PDF stream has invalid AES padding"}
    }

    for i in padding
    {
        if result[result.count - 1 - i] != padding
        {
            fail InvalidFormatError{"encrypted PDF stream has invalid AES padding"}
        }
    }

    result.count -= padding
    return result
}

impl PdfParser
{
    mtd skip()
    {
        while .pos < .bytes.count
        {
            if isWhite(.bytes[.pos])
            {
                .pos += 1
                continue
            }

            if .bytes[.pos] != '%'
            {
                break
            }

            while .pos < .bytes.count and .bytes[.pos] != '\n' and .bytes[.pos] != '\r'
            {
                .pos += 1
            }
        }
    }

    mtd const startsWith(text: string)->bool => .hasText(.pos, text)

    private mtd const hasText(position: u64, text: string)->bool
        => position + text.count <= .bytes.count and
           not Memory.compare(.bytes.buffer + position, text.buffer, text.count)

    mtd consumeWord(text: string)->bool
    {
        .skip()
        if not .startsWith(text)
        {
            return false
        }

        let end = .pos + text.count
        if end < .bytes.count and not isDelimiter(.bytes[end])
        {
            return false
        }

        .pos = end
        return true
    }

    mtd addNode(node: #move Node)->u32
        where ends .nodes
    {
        let result = cast(u32, .nodes.count)
        .nodes.add(#move node)
        return result
    }

    mtd parseUnsigned(value: *u64)->bool
    {
        .skip()
        if .pos >= .bytes.count or not isDigit(.bytes[.pos])
        {
            return false
        }

        var result = 0_u64
        while .pos < .bytes.count and isDigit(.bytes[.pos])
        {
            let digit = cast(u64, (.bytes[.pos] - '0'))
            if result > (Swag.U64.Max - digit) / 10
            {
                return false
            }

            result = result * 10 + digit
            .pos   += 1
        }

        deref value = result
        return true
    }

    mtd parseNumber()->u32 fail
        where ends .nodes
    {
        .skip()
        let start = .pos
        if .pos < .bytes.count and (.bytes[.pos] == '+' or .bytes[.pos] == '-')
        {
            .pos += 1
        }

        var hasDigit = false
        var hasDot   = false
        while .pos < .bytes.count
        {
            let c = .bytes[.pos]
            if isDigit(c)
            {
                hasDigit = true
                .pos     += 1
                continue
            }

            if c == '.' and not hasDot
            {
                hasDot = true
                .pos   += 1
                continue
            }

            break
        }

        if not hasDigit
        {
            fail InvalidFormatError{"PDF number has no digits"}
        }

        let spelling = cast(string, Swag.makeSlice(.bytes.buffer + start, .pos - start))
        if not hasDot
        {
            let first      = try StrConv.toS64(spelling)
            let afterFirst = .pos
            var generation = 0_u64
            if first >= 0 and .parseUnsigned(ref generation) and .consumeWord("R")
            {
                if cast(u64, first) > Swag.U32.Max
                {
                    fail UnsupportedFormatError{"PDF object number exceeds 32 bits"}
                }

                with var reference: Node
                {
                    .kind      = .Reference
                    .reference = cast(u32, first)
                    .referenceGeneration = generation <= Swag.U16.Max ? cast(u16, generation) : 0
                }

                return .addNode(#move reference)
            }

            .pos = afterFirst
            var integer: Node
            integer.kind    = .Integer
            integer.integer = first
            integer.real    = try StrConv.toF64(spelling)
            return .addNode(#move integer)
        }

        var real: Node
        real.kind = .Real
        real.real = try StrConv.toF64(spelling)
        return .addNode(#move real)
    }

    private mtd readNameText()->String
    {
        Swag.assert(.bytes[.pos] == '/')
        .pos += 1
        var result: #returntype
        var span = .pos
        while .pos < .bytes.count and not isDelimiter(.bytes[.pos])
        {
            if .bytes[.pos] == '#' and
               .pos + 2 < .bytes.count and
               isHex(.bytes[.pos + 1]) and
               isHex(.bytes[.pos + 2])
            {
                result += Swag.makeString(.bytes.buffer + span, .pos - span)
                result += Latin1.hexValue(.bytes[.pos + 1]) * 16 + Latin1.hexValue(.bytes[.pos + 2])
                .pos   += 3
                span   = .pos
            }
            else
            {
                .pos += 1
            }
        }

        result += Swag.makeString(.bytes.buffer + span, .pos - span)
        return result
    }

    mtd parseName()->u32 fail
        where ends .nodes
    {
        var node: Node
        node.kind = .Name
        node.text = #move .readNameText()
        return .addNode(#move node)
    }

    mtd parseLiteralString()->u32 fail
        where ends .nodes
    {
        Swag.assert(.bytes[.pos] == '(')
        .pos += 1
        var depth = 1_u32
        var node: Node
        node.kind = .String
        while .pos < .bytes.count and depth
        {
            // After one string without an end, a repair keeps the next ones inside their object.
            if .hasUnclosedString and .bytes[.pos] == 'e' and .startsWith("endobj")
            {
                break
            }

            var c = .bytes[.pos]
            .pos += 1
            if c == '\\'
            {
                if .pos >= .bytes.count
                {
                    break
                }

                c    = .bytes[.pos]
                .pos += 1
                switch c
                {
                case 'n':
                    node.text += '\n'

                case 'r':
                    node.text += '\r'

                case 't':
                    node.text += '\t'

                case 'b':
                    node.text += 8_u8

                case 'f':
                    node.text += 12_u8

                case '\n':
                    continue

                case '\r':
                    if .pos < .bytes.count and .bytes[.pos] == '\n'
                    {
                        .pos += 1
                    }

                    continue

                default:
                    if c >= '0' and c <= '7'
                    {
                        var value = cast(u32, (c - '0'))
                        for _ in 2 where .pos < .bytes.count and .bytes[.pos] >= '0' and .bytes[.pos] <= '7'
                        {
                            value = value * 8 + .bytes[.pos] - '0'
                            .pos  += 1
                        }

                        node.text += cast #bit (u8, value)
                    }
                    else
                    {
                        node.text += c
                    }
                }

                continue
            }

            if c == '('
            {
                depth     += 1
                node.text += c
                continue
            }

            if c == ')'
            {
                depth -= 1
                if depth
                {
                    node.text += c
                }

                continue
            }

            node.text += c
        }

        if depth
        {
            .hasUnclosedString = .isRepairing
            fail InvalidFormatError{"PDF literal string is not closed"}
        }

        return .addNode(#move node)
    }

    mtd parseHexString()->u32 fail
        where ends .nodes
    {
        Swag.assert(.bytes[.pos] == '<' and not .startsWith("<<"))
        .pos += 1
        var node: Node
        node.kind = .String
        var high = Swag.U8.Max
        while .pos < .bytes.count and .bytes[.pos] != '>'
        {
            let c = .bytes[.pos]
            .pos += 1
            if isWhite(c)
            {
                continue
            }

            if not isHex(c)
            {
                // A repair ends the string before what can only follow it.
                if .isRepairing and isDelimiter(c)
                {
                    .pos -= 1
                    return .addNode(#move node)
                }

                fail InvalidFormatError{"PDF hexadecimal string contains a non-hexadecimal byte"}
            }

            let value = Latin1.hexValue(c)
            if high == Swag.U8.Max
            {
                high = value
            }
            else
            {
                node.text += high * 16 + value
                high      = Swag.U8.Max
            }
        }

        if .pos >= .bytes.count
        {
            fail InvalidFormatError{"PDF hexadecimal string is not closed"}
        }

        .pos += 1
        if high != Swag.U8.Max
        {
            node.text += high * 16
        }

        return .addNode(#move node)
    }

    mtd parseArray()->u32 fail
        where ends .nodes
    {
        Swag.assert(.bytes[.pos] == '[')
        .pos += 1
        var node: Node
        node.kind = .Array
        for
        {
            .skip()
            if .pos >= .bytes.count
            {
                // Ending here keeps a repair linear: a failure would make each container read the rest again.
                if .isRepairing
                {
                    break
                }

                fail InvalidFormatError{"PDF array is not closed"}
            }

            if .bytes[.pos] == ']'
            {
                .pos += 1
                break
            }

            if .isRepairing
            {
                if .startsWith(">>") or .atObjectEnd()
                {
                    break
                }

                let start = .pos
                let value = catch .parseValue()
                {
                    .skipDamagedToken(start)
                    continue
                }

                node.values.add(value)
                continue
            }

            node.values.add(try .parseValue())
        }

        return .addNode(#move node)
    }

    mtd parseDictionary()->u32 fail
        where ends .nodes
    {
        Swag.assert(.startsWith("<<"))
        .pos += 2
        var node: Node
        node.kind = .Dictionary
        for
        {
            .skip()
            if .startsWith(">>")
            {
                .pos += 2
                break
            }

            if .isRepairing and (.pos >= .bytes.count or .atObjectEnd())
            {
                break
            }

            if .pos >= .bytes.count or .bytes[.pos] != '/'
            {
                if .isRepairing
                {
                    .skipDamagedToken(.pos)
                    continue
                }

                fail InvalidFormatError{"PDF dictionary needs a name key"}
            }

            let key = #move .readNameText()
            if .isRepairing
            {
                .skip()
                if .atObjectEnd()
                {
                    break
                }

                let start = .pos
                let value = catch .parseValue()
                {
                    .pos = start
                    if start < .bytes.count and .bytes[start] != '>'
                    {
                        .skipDamagedToken(start)
                    }

                    continue
                }

                node.entries[key] = value
                continue
            }

            node.entries[key] = try .parseValue()
        }

        return .addNode(#move node)
    }

    // Returns whether the parser is where an object can only end, whatever its containers still wait for.
    private mtd atObjectEnd()->bool
    {
        if .startsWith("endobj") or .startsWith("stream") or .startsWith("endstream")
        {
            return true
        }

        // The next object starts, and this one has lost its end.
        let start = .pos
        defer .pos = start
        var number, generation: u64
        return .parseUnsigned(ref number) and .parseUnsigned(ref generation) and .consumeWord("obj")
    }

    // Continues after the token at `start`, which no value could be read from.
    private mtd skipDamagedToken(start: u64)
    {
        .pos = start
        while .pos < .bytes.count and not isDelimiter(.bytes[.pos])
        {
            .pos += 1
        }

        if .pos == start and start < .bytes.count
        {
            .pos += 1
        }
    }

    mtd parseValue()->u32 fail
        where ends .nodes
    {
        const MaxValueDepth = 256
        if .valueDepth == MaxValueDepth
        {
            fail UnsupportedFormatError{"PDF value nesting exceeds the supported depth"}
        }

        .valueDepth += 1
        defer .valueDepth -= 1
        .skip()
        if .pos >= .bytes.count
        {
            fail InvalidFormatError{"PDF value is missing"}
        }

        let c = .bytes[.pos]
        if c == '/'
        {
            return try .parseName()
        }

        if c == '('
        {
            return try .parseLiteralString()
        }

        if c == '['
        {
            return try .parseArray()
        }

        if c == '<'
        {
            if .startsWith("<<")
            {
                return try .parseDictionary()
            }

            return try .parseHexString()
        }

        if isDigit(c) or c == '+' or c == '-' or c == '.'
        {
            return try .parseNumber()
        }

        var node: Node
        if .consumeWord("true")
        {
            node.kind    = .Boolean
            node.boolean = true
        }
        else if .consumeWord("false")
        {
            node.kind = .Boolean
        }
        else if not .consumeWord("null")
        {
            fail InvalidFormatError{"PDF value uses an unknown token"}
        }

        return .addNode(#move node)
    }

    // Resolves a forward indirect integer before the main object scan has reached it. Stream
    // lengths are commonly stored in the object immediately after the stream, and scanning for
    // `endstream` cannot distinguish a delimiter newline from a final data byte with value 10.
    mtd findForwardIntegerObject(objectNumber: u32)->s64
    {
        // The object is normally the next one. Many streams with a damaged length would each cost the whole file.
        const MaxSearches = 4
        var probe = PdfParser{bytes: .bytes, pos: .pos}
        defer .searchedLengthBytes += probe.pos - .pos
        while probe.pos < probe.bytes.count and .searchedLengthBytes < MaxSearches * .bytes.count
        {
            let start = probe.pos
            var number, generation: u64
            if probe.parseUnsigned(ref number) and
               probe.parseUnsigned(ref generation) and
               number == objectNumber and
               probe.consumeWord("obj")
            {
                var parseErrorOutcome: Swag.Error
                var valueId: #decltype(expect probe.parseValue())
                catch { valueId = try probe.parseValue() } into parseErrorOutcome
                let parseError = parseErrorOutcome.value()
                if parseError == null and probe.nodes[valueId].kind == .Integer
                {
                    return probe.nodes[valueId].integer
                }
            }

            probe.pos = start + 1
        }

        return -1
    }

    mtd declaredStreamLength(nodeId: u32)->s64
        where ends .nodes
    {
        let raw = .dictRaw(nodeId, "Length")
        let id  = .resolve(raw)
        if id != InvalidNode and .nodes[id].kind == .Integer
        {
            return .nodes[id].integer
        }

        if raw != InvalidNode and .nodes[raw].kind == .Reference
        {
            return .findForwardIntegerObject(.nodes[raw].reference)
        }

        return -1
    }

    // Gives a dictionary the stream that follows it, if there is one.
    //
    // A length that does not lead to the end of the stream is wrong, and the marker then tells the end.
    mtd attachStream(nodeId: u32)
        where ends .nodes
    {
        let saved = .pos
        if not .consumeWord("stream")
        {
            .pos = saved
            return
        }

        if .pos < .bytes.count and .bytes[.pos] == '\r'
        {
            .pos += 1
        }

        if .pos < .bytes.count and .bytes[.pos] == '\n'
        {
            .pos += 1
        }

        let start = .pos
        let declaredLength = .declaredStreamLength(nodeId)
        if declaredLength >= 0 and cast(u64, declaredLength) <= .bytes.count - start
        {
            let length = cast(u64, declaredLength)
            .pos = start + length
            if .consumeWord("endstream")
            {
                .nodes[nodeId].stream = .bytes[start until start + length]
                return
            }
        }

        let end    = .findStreamEnd(start)
        var length = end - start
        while length and (.bytes[start + length - 1] == '\n' or .bytes[start + length - 1] == '\r')
        {
            length -= 1
        }

        .nodes[nodeId].stream = .bytes[start until start + length]
        .pos = end
        discard .consumeWord("endstream")
    }

    // Returns where the marker after a stream is, or the end of the object or of the file when it is missing.
    private mtd const findStreamEnd(start: u64)->u64
    {
        var result = start
        for
        {
            result = Utf8.indexOf(.bytes, "end", result)
            if result == Swag.U64.Max
            {
                return .bytes.count
            }

            if .hasText(result, "endstream") or .hasText(result, "endobj")
            {
                return result
            }

            result += 3
        }
    }

    // Positions the file on its header and drops anything written before it.
    //
    // The header is located within a bounded prefix rather than required at byte zero: a file
    // recovered from a mail body or a sloppy concatenation carries a preamble, and every offset
    // in the file is relative to the header, not to the container around it.
    mtd locateHeader() fail
    {
        const HeaderSearchLimit = 1024_u64
        var headerPos = Swag.U64.Max
        if .bytes.count >= 8
        {
            let last = Math.min(.bytes.count - 5, HeaderSearchLimit)
            for i in 0 to last
            {
                if not Memory.compare(.bytes.buffer + i, ("%PDF-").buffer, 5)
                {
                    headerPos = i
                    break
                }
            }
        }

        if headerPos == Swag.U64.Max
        {
            fail InvalidFormatError{"input has no PDF header"}
        }

        if headerPos
        {
            .bytes = Swag.makeSlice(.bytes.buffer + headerPos, .bytes.count - headerPos)
        }
    }

    // Parses every object in the file, keeping the last definition of each number.
    //
    // This is the repair path, not the primary one: it costs the whole file and cannot tell
    // `5 0 obj` from `5 1 obj`. It runs once, when the cross-reference chain is missing,
    // damaged, or points somewhere an object is not.
    //
    // Damage never stops the scan: it costs the value it is in. Only a cancellation fails.
    mtd scanObjects(cancellable = false) fail
    {
        if .hasScanned
        {
            return
        }

        // An object the index already produced is the one the file's own trailer chose. Every
        // other number keeps the last definition the scan meets, which is the only ordering a
        // file with no usable index offers.
        var indexed: HashTable!{u32, bool}
        for number in .objects
        {
            indexed[number] = true
        }

        .hasScanned  = true
        .isRepairing = true
        .pos         = 0
        defer
        {
            .isRepairing       = false
            .hasUnclosedString = false
        }

        var nextCancellationCheck = 0_u64
        while .pos < .bytes.count
        {
            if cancellable and .pos >= nextCancellationCheck
            {
                try checkDecodeCancellation()
                nextCancellationCheck = .pos + 4096
            }

            let start        = .pos
            var objectNumber = 0_u64
            var generation   = 0_u64
            if not .parseUnsigned(ref objectNumber) or
               not .parseUnsigned(ref generation) or
               not .consumeWord("obj") or
               objectNumber > Swag.U32.Max
            {
                .pos = start + 1
                continue
            }

            let number = cast(u32, objectNumber)
            let body   = .pos
            if .atObjectEnd()
            {
                continue
            }

            let nodeId = catch .parseValue()
            {
                .pos = body
                continue
            }

            .identifyObject(nodeId, number, generation)
            if .nodes[nodeId].kind == .Dictionary
            {
                .attachStream(nodeId)
            }

            if not indexed.tryFind(number)
            {
                .objects[number]       = nodeId
                .objectOffsets[number] = start
            }

            discard .consumeWord("endobj")
        }

        .scanTrailers()
    }

    // Records the indirect object a node was read from, which its decryption key derives from.
    private mtd identifyObject(nodeId, number: u32, generation: u64)
    {
        .nodes[nodeId].objectNumber     = number
        .nodes[nodeId].objectGeneration = cast(u16, Math.min(generation, Swag.U16.Max))
        .nodes[nodeId].hasObjectNumber  = true
    }

    // Runs the repair scan once, and only once.
    mtd ensureScanned(cancellable = false)
    {
        if .hasScanned
        {
            return
        }

        catch .scanObjects(cancellable)
        .expandObjectStreams()
    }

    // Follows `startxref` and the `/Prev` chain, newest section first.
    //
    // Reading the index is what an incremental update means: a revision that reinstates an
    // earlier object has to win over the one it replaced, and file order cannot say which of
    // two definitions is the newer. Returns whether anything usable was found; a file whose
    // index is damaged falls back to the scan.
    mtd readXrefChain()->bool
        where ends .nodes
    {
        var next = .findStartXref()
        if next == Swag.U64.Max
        {
            return false
        }

        var visited: Array!{u64}
        for _ in 64
        {
            if Swag.isCancelled() or next >= .bytes.count
            {
                break
            }

            var seen = false
            for offset in visited where offset == next
            {
                seen = true
                break
            }

            if seen
            {
                break
            }

            visited.add(next)

            let section = .readXrefSection(next)
            if not section.ok or not section.hasPrev
            {
                break
            }

            next = section.prev
        }

        return not .xref.isEmpty()
    }

    // Returns the offset the last `startxref` of the file names.
    mtd findStartXref()->u64
    {
        const TailSearchLimit = 2048_u64
        const Marker = "startxref"
        let size  = .bytes.count
        let tail  = size > TailSearchLimit ? size - TailSearchLimit : 0
        let found = Utf8.lastIndexOf(.bytes[tail until size], Marker)
        if found == Swag.U64.Max
        {
            return Swag.U64.Max
        }

        .pos = tail + found + Marker.count
        var offset = 0_u64
        if not .parseUnsigned(ref offset)
        {
            return Swag.U64.Max
        }

        return offset
    }

    // Reads one section of the chain, in whichever of the two forms it is written.
    mtd readXrefSection(offset: u64)->struct { ok, hasPrev: bool, prev: u64 }
        where ends .nodes
    {
        var result: #returntype
        if offset >= .bytes.count
        {
            return result
        }

        .pos = offset
        if .consumeWord("xref")
        {
            return .readClassicXref()
        }

        return .readXrefStreamSection(offset)
    }

    // A standard row has ten offset digits, a space, five generation digits, a space
    // and an entry type. Other spellings still use the tolerant token reader.
    private mtd readClassicXrefRow(position, generation: *u64, kind: *u8)->bool
    {
        using Math.Simd
        .skip()
        if .bytes.count - .pos >= 18
        {
            let row = .bytes.buffer + .pos
            if row[10] == ' ' and row[16] == ' ' and (row[17] == 'n' or row[17] == 'f')
            {
                let digits = load(row) - splat('0'_u8)
                const DigitLanes = 0xFBFF_u32
                if (Swag.vecMask(cast #bit(U8x16, digits <= splat(9_u8))) & DigitLanes) == DigitLanes
                {
                    const Pair = cast(S8x16, [10_s8, 1, 10, 1, 10, 1, 10, 1, 10, 1, 0, 1, 10, 1, 10, 1])
                    const Quad = cast(S16x8, [100_s16, 1, 100, 1, 1, 0, 100, 1])
                    let pairs = mulAddPairs(digits, Pair)
                    let quads = mulAddPairs(pairs, Quad)
                    deref position   = (cast(u64, quads[0]) * 10000 + cast(u64, quads[1])) * 100 + cast(u64, quads[2])
                    deref generation = cast(u64, pairs[5]) * 10000 + cast(u64, quads[3])
                    deref kind       = row[17]
                    .pos             += 18
                    return true
                }
            }
        }

        if not .parseUnsigned(position) or not .parseUnsigned(generation)
        {
            return false
        }

        .skip()
        if .pos >= .bytes.count
        {
            return false
        }

        deref kind = .bytes[.pos]
        .pos       += 1
        return true
    }

    // Reads a classic cross-reference table and the trailer that follows it.
    mtd readClassicXref()->struct { ok, hasPrev: bool, prev: u64 }
        where ends .nodes
    {
        var result: #returntype
        for
        {
            .skip()
            if .startsWith("trailer")
            {
                break
            }

            var first = 0_u64
            var count = 0_u64
            if not .parseUnsigned(ref first) or not .parseUnsigned(ref count)
            {
                return result
            }

            if first > Swag.U32.Max or count > Swag.U32.Max
            {
                return result
            }

            for i in count
            {
                if (i & 255) == 0 and Swag.isCancelled()
                {
                    return result
                }

                var position, generation: u64
                var kind: u8
                if not .readClassicXrefRow(ref position, ref generation, ref kind)
                {
                    return result
                }

                let number = first + i
                if number > Swag.U32.Max
                {
                    continue
                }

                var entry: XrefEntry
                entry.generation = generation <= Swag.U16.Max ? cast(u16, generation) : 0
                if kind == 'n'
                {
                    entry.kind   = .Offset
                    entry.offset = position
                }

                .recordXrefEntry(cast(u32, number), entry)
            }
        }

        if not .consumeWord("trailer")
        {
            return result
        }

        .skip()
        if not .startsWith("<<")
        {
            return result
        }

        let dictId = catch .parseDictionary() { return result }

        result.ok = true
        .recordTrailer(dictId)

        // A hybrid file keeps its compressed objects in a stream a classic table cannot
        // describe, and names that stream here for readers that understand one.
        let hybrid = .dictRaw(dictId, "XRefStm")
        if hybrid != InvalidNode and .nodes[hybrid].kind == .Integer and .nodes[hybrid].integer >= 0
        {
            let savedPos = .pos
            discard .readXrefSection(cast(u64, .nodes[hybrid].integer))
            .pos = savedPos
        }

        result = .withPrevious(result, dictId)
        return result
    }

    // Reads a cross-reference stream, the form every file with compressed objects uses.
    mtd readXrefStreamSection(offset: u64)->struct { ok, hasPrev: bool, prev: u64 }
        where ends .nodes
    {
        var result: #returntype
        .pos = offset
        var number, generation: u64
        if not .parseUnsigned(ref number) or
           not .parseUnsigned(ref generation) or
           not .consumeWord("obj")
        {
            return result
        }

        var parseErrorOutcome: Swag.Error
        var nodeId: #decltype(expect .parseValue())
        catch { nodeId = try .parseValue() } into parseErrorOutcome
        let parseError = parseErrorOutcome.value()
        if parseError != null or .nodes[nodeId].kind != .Dictionary
        {
            return result
        }

        .attachStream(nodeId)
        if .name(.dict(nodeId, "Type")) != "XRef"
        {
            return result
        }

        // The three field widths are what the entries are written in; a zero width means the
        // field is not stored and takes its default.
        let widthsId = .resolve(.dictRaw(nodeId, "W"))
        if widthsId == InvalidNode or
           .nodes[widthsId].kind != .Array or
           .nodes[widthsId].values.count < 3
        {
            return result
        }

        var widths: [3] u64
        for i in 3
        {
            let width = .integer(.nodes[widthsId].values[i], -1)
            if width < 0 or width > 8
            {
                return result
            }

            widths[i] = cast(u64, width)
        }

        let entryBytes = widths[0] + widths[1] + widths[2]
        if not entryBytes
        {
            return result
        }

        var owned: Array!{u8}
        let data = catch .decodeStreamView(nodeId, ref owned) { return result }

        // The index defaults to every object the file declares.
        var ranges: Array!{u64}
        let indexId = .resolve(.dictRaw(nodeId, "Index"))
        if indexId != InvalidNode and .nodes[indexId].kind == .Array
        {
            for value in .nodes[indexId].values
            {
                ranges.add(cast(u64, Math.max(0_s64, .integer(value))))
            }
        }
        else
        {
            ranges.add(0)
            ranges.add(cast(u64, Math.max(0_s64, .integer(.dict(nodeId, "Size")))))
        }

        if .xref.isEmpty() and ranges.count == 2 and ranges[0] <= Swag.U32.Max
        {
            // A single, unread range can reserve the number of records actually present.
            let records = Math.min(ranges[1], data.count / entryBytes, cast(u64, Swag.U32.Max) - ranges[0] + 1)
            if records >= 64 and records <= 65536
            {
                .xref.reserve(records * 2)
            }
        }

        var cursor = 0_u64
        var range  = 0_u64
        while range + 1 < ranges.count
        {
            let firstNumber = ranges[range]
            let entryCount  = ranges[range + 1]
            range += 2
            for i in entryCount
            {
                if (i & 255) == 0 and Swag.isCancelled()
                {
                    return result
                }

                if cursor + entryBytes > data.count
                {
                    break
                }

                var fields: [3] u64
                for k in 3
                {
                    var value = 0_u64
                    for _ in widths[k]
                    {
                        value  = (value << 8) | cast(u64, data[cursor])
                        cursor += 1
                    }

                    fields[k] = value
                }

                // A stored type of zero is a free entry, and an absent type field means the
                // ordinary uncompressed form.
                let kind   = widths[0] ? fields[0] : 1
                let number = firstNumber + i
                if number > Swag.U32.Max
                {
                    continue
                }

                var entry: XrefEntry
                if kind == 1
                {
                    entry.kind       = .Offset
                    entry.offset     = fields[1]
                    entry.generation = fields[2] <= Swag.U16.Max ? cast(u16, fields[2]) : 0
                }
                else if kind == 2
                {
                    if fields[1] > Swag.U32.Max or fields[2] > Swag.U32.Max
                    {
                        continue
                    }

                    entry.kind          = .InStream
                    entry.container     = cast(u32, fields[1])
                    entry.indexInStream = cast(u32, fields[2])
                }

                .recordXrefEntry(cast(u32, number), entry)
            }
        }

        result.ok = true
        .recordTrailer(nodeId)
        result = .withPrevious(result, nodeId)
        return result
    }

    // Fills in where the previous section of the chain starts, when the trailer names one.
    mtd withPrevious(section: struct { ok, hasPrev: bool, prev: u64 }, dictId: u32)->struct { ok, hasPrev: bool, prev: u64 }
        where ends .nodes
    {
        var result: #returntype = section
        let previous = .dictRaw(dictId, "Prev")
        if previous != InvalidNode and
           .nodes[previous].kind == .Integer and
           .nodes[previous].integer >= 0
        {
            result.hasPrev = true
            result.prev    = cast(u64, .nodes[previous].integer)
        }

        return result
    }

    // Files an entry unless a newer section of the chain already named that object.
    mtd recordXrefEntry(number: u32, entry: XrefEntry)
    {
        .xref.add(number, entry, updateValue: false)
    }

    // Imports a value from an object stream or an inline image dictionary.
    // Those contexts contain values without an attached stream body.
    mtd importNode(source: *const PdfParser, sourceId: u32, imported: *HashTable!{u32, u32})->u32
        where ends .nodes
    {
        let existing = imported.tryFind(sourceId)
        if existing
        {
            return existing.value
        }

        let sourceNode = ref source.nodes[sourceId]
        var node: Node
        node.kind      = sourceNode.kind
        node.integer   = sourceNode.integer
        node.real      = sourceNode.real
        node.boolean   = sourceNode.boolean
        node.text      = sourceNode.text
        node.reference = sourceNode.reference
        let result = .addNode(#move node)
        imported[sourceId] = result

        // Recursive imports can grow the node array, so reacquire the destination after
        // each child returns.
        for value in sourceNode.values
        {
            let importedValue = .importNode(source, value, imported)
            .nodes[result].values.add(importedValue)
        }

        for key, value in sourceNode.entries
        {
            let importedValue = .importNode(source, value, imported)
            .nodes[result].entries[deref key] = importedValue
        }

        return result
    }

    // Adds what the object streams found by the repair scan hold, once their content can be decrypted.
    //
    // Of two definitions of an object, the one written later in the file wins.
    mtd expandObjectStreams()
        where ends .nodes
    {
        if .hasExpandedStreams or (.isEncrypted and not .isUnlocked)
        {
            return
        }

        .hasExpandedStreams = true
        var containers: Array!{struct { number: u32, offset: u64 }}
        for number, offset in .objectOffsets
        {
            containers.add({number, offset})
        }

        Slice.sort(containers.toSlice(), func(left, right) => left.offset <=> right.offset)
        for container in containers
        {
            if Swag.isCancelled()
            {
                return
            }

            let stream = .objectStream(container.number) orelse continue
            for number, index in stream.numbers
            {
                let known    = .objects.tryFind(number)
                let position = .objectOffsets.tryFind(number)
                if known and (not position or position.value > container.offset)
                {
                    continue
                }

                let nodeId = .parseObjectInStream(container.number, cast(u32, index))
                if nodeId != InvalidNode
                {
                    .objects[number]       = nodeId
                    .objectOffsets[number] = container.offset
                }
            }
        }
    }

    // Records the document roots named by every trailer and cross-reference stream.
    //
    // The object scan above is deliberately position-independent, so the trailer is read
    // for the entries only it carries: which object is the catalog, which one holds the
    // metadata, and whether the file declares encryption. A file whose trailer is damaged
    // still decodes through the catalog search in `decodeDocument`.
    mtd scanTrailers()
        where ends .nodes
    {
        var scanned: Array!{u32}
        for _, nodeId in .objects
        {
            scanned.add(nodeId)
        }

        for nodeId in scanned
        {
            let id = .resolve(nodeId)
            if id != InvalidNode and .name(.dict(id, "Type")) == "XRef"
            {
                .recordTrailer(id, false)
            }
        }

        var search = 0_u64
        for
        {
            let found = Utf8.indexOf(.bytes, "trailer", search)
            if found == Swag.U64.Max
            {
                break
            }

            search = found + ("trailer").count
            .pos   = search
            .skip()
            if not .startsWith("<<")
            {
                continue
            }

            var parseErrorOutcome: Swag.Error
            var dictId: #decltype(expect .parseDictionary())
            catch { dictId = try .parseDictionary() } into parseErrorOutcome
            let parseError = parseErrorOutcome.value()
            if parseError == null
            {
                .recordTrailer(dictId, false)
            }
        }
    }

    // Remembers what a trailer names, without following any of it.
    //
    // The chain is walked newest first, so the first trailer that names a root is the one the
    // file's latest revision chose, and a trailer carrying only /Prev never overwrites an entry
    // it does not name. Nothing is resolved here: the object a trailer names usually lives in a
    // section the walk has not reached yet, and resolving it now would fall back to the scan the
    // index exists to avoid. The scan meets its trailers in file order instead, so there the
    // last one wins.
    mtd recordTrailer(dictId: u32, preferExisting = true)
        where ends .nodes
    {
        let root = .dictRaw(dictId, "Root")
        if root != InvalidNode and (not preferExisting or .trailerRoot == InvalidNode)
        {
            .trailerRoot = root
        }

        let info = .dictRaw(dictId, "Info")
        if info != InvalidNode and (not preferExisting or .trailerInfo == InvalidNode)
        {
            .trailerInfo = info
        }

        if .dictRaw(dictId, "Encrypt") != InvalidNode
        {
            .isEncrypted = true
            if not preferExisting or .trailerEncrypt == InvalidNode
            {
                .trailerEncrypt = .dictRaw(dictId, "Encrypt")
            }
        }

        let id = .dictRaw(dictId, "ID")
        if id != InvalidNode and (not preferExisting or .trailerId == InvalidNode)
        {
            .trailerId = id
        }
    }

    // Returns the node an indirect reference names, following a chain of them.
    mtd resolve(nodeId: u32)->u32
        where ends .nodes
    {
        var result = nodeId
        for _ in 32
        {
            if result >= .nodes.count or .nodes[result].kind != .Reference
            {
                return result
            }

            let target = .objectNode(.nodes[result].reference, .nodes[result].referenceGeneration)
            if target == InvalidNode
            {
                return InvalidNode
            }

            result = target
        }

        return InvalidNode
    }

    // Returns the node of one indirect object, parsing it the first time it is asked for.
    //
    // This is what makes opening a document cost its trailer chain rather than its length: an
    // object nothing reaches is never read, and a page that is never displayed is never parsed.
    mtd objectNode(number: u32, _: u16)->u32
        where ends .nodes
    {
        let known = .objects.tryFind(number)
        if known
        {
            return known.value
        }

        let indexed = .xref.tryFind(number)
        if indexed
        {
            // A reference whose generation disagrees with the index is still followed. Writers
            // disagree about generations far more often than they disagree about offsets, and
            // refusing the object would lose content the file plainly means to carry.
            let node = .parseIndexedObject(number, indexed.value)
            if node != InvalidNode
            {
                .objects[number] = node
                return node
            }
        }

        // Either the file has no usable index, or it points somewhere the object is not.
        .ensureScanned()
        let scanned = .objects.tryFind(number)
        return scanned ? scanned.value : InvalidNode
    }

    mtd parseIndexedObject(number: u32, entry: XrefEntry)->u32
        where ends .nodes
    {
        if entry.kind == .Offset
        {
            return .parseObjectAt(number, entry.offset)
        }

        if entry.kind == .InStream
        {
            return .parseObjectInStream(entry.container, entry.indexInStream)
        }

        return InvalidNode
    }

    // Parses `N G obj` at one byte offset, leaving the parser where it found it.
    //
    // A stream length stated as a forward reference makes this reenter, so the position is
    // saved and the nesting is bounded rather than trusted.
    mtd parseObjectAt(number: u32, offset: u64)->u32
        where ends .nodes
    {
        if offset >= .bytes.count or .objectDepth >= 32
        {
            return InvalidNode
        }

        let savedPos = .pos
        .objectDepth += 1
        defer
        {
            .objectDepth -= 1
            .pos         = savedPos
        }

        .pos = offset
        var found, generation: u64
        if not .parseUnsigned(ref found) or
           not .parseUnsigned(ref generation) or
           not .consumeWord("obj")
        {
            return InvalidNode
        }

        if found != cast(u64, number)
        {
            return InvalidNode
        }

        let nodeId = catch .parseValue() { return InvalidNode }
        .identifyObject(nodeId, number, generation)
        if .nodes[nodeId].kind == .Dictionary
        {
            .attachStream(nodeId)
        }

        return nodeId
    }

    // Parses one object out of a compressed object stream.
    mtd parseObjectInStream(container: u32, index: u32)->u32
    {
        if .objectDepth >= 32
        {
            return InvalidNode
        }

        let stream = .objectStream(container)
        if not stream or index >= stream.offsets.count
        {
            return InvalidNode
        }

        let position = stream.first + stream.offsets[index]
        if position >= stream.data.count
        {
            return InvalidNode
        }

        let savedBytes = .bytes
        let savedPos   = .pos
        let repairing  = .isRepairing
        .objectDepth += 1
        .isRepairing = .hasScanned
        defer
        {
            .objectDepth -= 1
            .bytes       = savedBytes
            .pos         = savedPos
            .isRepairing = repairing
        }

        .bytes = stream.data.toSlice()
        .pos   = position
        var parseErrorOutcome: Swag.Error
        var nodeId: #decltype(expect .parseValue())
        catch { nodeId = try .parseValue() } into parseErrorOutcome
        let parseError = parseErrorOutcome.value()
        return parseError == null ? nodeId : InvalidNode
    }

    // Returns one expanded object stream, decompressing it the first time it is needed.
    mtd objectStream(container: u32)->maybe *ObjectStream
    {
        let existing = .objectStreamIndex.tryFind(container)
        if existing
        {
            return .objectStreams[existing.value]
        }

        let streamId = .objectNode(container, 0)
        if streamId == InvalidNode or .name(.dict(streamId, "Type")) != "ObjStm"
        {
            return null
        }

        let count = .integer(.dict(streamId, "N"))
        let first = .integer(.dict(streamId, "First"))
        if count < 0 or first < 0
        {
            return null
        }

        // Object resolution must finish independently of cancellation. Otherwise a valid
        // compressed object may look missing and trigger repair of the shared parser state.
        let decoded = catch .decodeStream(streamId, cancellable: false) orelse .decodeStreamPrefix(streamId)
        if cast(u64, first) > decoded.count
        {
            return null
        }

        let result = .objectStreams.addNew()
        .objectStreamIndex[container] = cast(u32, (.objectStreams.count - 1))
        result.data  = decoded
        result.first = cast(u64, first)

        var header = PdfParser{bytes: result.data.toSlice()}
        for _ in cast(u64, count)
        {
            var objectNumber = 0_u64
            var objectOffset = 0_u64
            if not header.parseUnsigned(ref objectNumber) or
               not header.parseUnsigned(ref objectOffset) or
               objectNumber > Swag.U32.Max
            {
                break
            }

            result.numbers.add(cast(u32, objectNumber))
            result.offsets.add(objectOffset)
        }

        return result
    }

    mtd dictRaw(nodeId: u32, key: string)->u32
        where ends .nodes
    {
        let id = .resolve(nodeId)
        if id == InvalidNode or .nodes[id].kind != .Dictionary
        {
            return InvalidNode
        }

        let entry = .nodes[id].entries.tryFind(key)
        return entry ? entry.value : InvalidNode
    }

    mtd dict(nodeId: u32, key: string)->u32
        where ends .nodes => .resolve(.dictRaw(nodeId, key))

    mtd name(nodeId: u32)->string
        where ends .nodes
    {
        let id = .resolve(nodeId)
        return id != InvalidNode and .nodes[id].kind == .Name ? .nodes[id].text.toString() : ""
    }

    mtd integer(nodeId: u32, fallback = 0_s64)->s64
        where ends .nodes
    {
        let id = .resolve(nodeId)
        if id == InvalidNode
        {
            return fallback
        }

        if .nodes[id].kind == .Integer
        {
            return .nodes[id].integer
        }

        return fallback
    }

    mtd number(nodeId: u32, fallback = 0.0)->f64
        where ends .nodes
    {
        let id = .resolve(nodeId)
        if id == InvalidNode
        {
            return fallback
        }

        if .nodes[id].kind == .Integer
        {
            return .nodes[id].real
        }

        if .nodes[id].kind == .Real
        {
            return .nodes[id].real
        }

        return fallback
    }

    mtd boolean(nodeId: u32, fallback = false)->bool
        where ends .nodes
    {
        let id = .resolve(nodeId)
        if id == InvalidNode or .nodes[id].kind != .Boolean
        {
            return fallback
        }

        return .nodes[id].boolean
    }

    mtd stringValue(nodeId: u32)->string
        where ends .nodes
    {
        let id = .resolve(nodeId)
        return id != InvalidNode and .nodes[id].kind == .String ? .nodes[id].text.toString() : ""
    }

    mtd hasStreamFilters(nodeId: u32)->bool
        where ends .nodes => .readStreamFilters(nodeId).count != 0

    // Keep the first filter in a local value. A wrapper chain only needs compact
    // codes for the remaining filters instead of copies of their names.
    private mtd readStreamFilters(nodeId: u32, rest: maybe *Array!{StreamFilter} = null)->struct {first: StreamFilter, count: u64}
    {
        var result: #returntype
        let filterId = .dict(nodeId, "Filter")
        if filterId == InvalidNode
        {
            return result
        }

        if .nodes[filterId].kind == .Name
        {
            return {first: streamFilterCode(.nodes[filterId].text.toString()), count: 1}
        }

        if .nodes[filterId].kind == .Array
        {
            let filters = .nodes[filterId].values.toSlice()
            for value in filters
            {
                let name = .name(value)
                if not name.count
                {
                    continue
                }

                let code = streamFilterCode(name)
                if not result.count
                {
                    result.first = code
                    result.count = 1
                    if not rest
                    {
                        return result
                    }
                }
                else
                {
                    rest!.add(code)
                    result.count += 1
                }
            }
        }

        return result
    }

    // Returns the parameter dictionary that applies to the filter at `index`.
    mtd filterParameters(nodeId: u32, index: u64)->u32
        where ends .nodes
    {
        let parametersId = .dict(nodeId, "DecodeParms")
        if parametersId == InvalidNode
        {
            return InvalidNode
        }

        if .nodes[parametersId].kind != .Array
        {
            return parametersId
        }

        if index >= .nodes[parametersId].values.count
        {
            return InvalidNode
        }

        return .resolve(.nodes[parametersId].values[index])
    }

    // Finds the trailing image codec without building a copy of the filter chain.
    mtd imageCodec(nodeId: u32)->string
        where ends .nodes
    {
        let filter = .dict(nodeId, "Filter")
        if filter == InvalidNode
        {
            return ""
        }

        switch .nodes[filter].kind
        {
        case .Name:
            return imageCodecForFilter(.nodes[filter].text.toString())

        case .Array:
            let filters = .nodes[filter].values.toSlice()
            for i in filters.count
            {
                let name = .name(filters[filters.count - i - 1])
                if name.count
                {
                    return imageCodecForFilter(name)
                }
            }

        default:
            break
        }

        return ""
    }

    // Reads only the byte wrappers supported on a JBIG2 shared dictionary stream.
    // These wrappers cannot recurse into another image stream.
    private mtd readJbig2Globals(nodeId: u32, owned: *Array!{u8})->[..] const u8 fail
    {
        let id = .resolve(nodeId)
        if id == InvalidNode
        {
            fail InvalidFormatError{"PDF JBIG2 globals reference is unresolved"}
        }

        if .nodes[id].kind == .Null
        {
            return []
        }

        if .nodes[id].kind != .Dictionary or not cast(maybe [*] const u8, .nodes[id].stream.buffer)
        {
            fail InvalidFormatError{"PDF JBIG2 globals must refer to a stream"}
        }

        let bytes = .nodes[id].stream
        if bytes.count > Jbig2GlobalsByteLimit
        {
            fail UnsupportedFormatError{"PDF JBIG2 globals exceed the encoded byte limit"}
        }

        let filter = .dict(id, "Filter")
        if filter == InvalidNode or .nodes[filter].kind == .Null
        {
            return bytes
        }

        var name = .name(filter)
        if .nodes[filter].kind == .Array and .nodes[filter].values.count == 1
        {
            name = .name(.nodes[filter].values[0])
        }

        switch streamFilterCode(name)
        {
        case .AsciiHex:
            deref owned = #move try decodeAsciiHex(bytes)

        case .Flate:
            if .integer(.dict(.filterParameters(id, 0), "Predictor"), 1) != 1
            {
                fail UnsupportedFormatError{"PDF JBIG2 globals do not support Flate predictors"}
            }

            var zlib: Compress.ZLib
            deref owned = #move try zlib.decompress(bytes, maxOutputSize: Jbig2GlobalsByteLimit)

        default:
            fail UnsupportedFormatError{"PDF JBIG2 globals stream filter is unsupported"}
        }

        return owned.toSlice()
    }

    // Expands a stream through its filter chain.
    //
    // With `stopAtImageCodec`, a trailing image codec is left untouched and its input
    // bytes are returned, which is what imageCodec names.
    mtd decodeStream(nodeId: u32, stopAtImageCodec = false, outputHint = 0_u64, maxOutputSize = Swag.U64.Max, cancellable = true)->Array!{u8} fail
        where ends .nodes
    {
        var result: #returntype
        let input = try .decodeStreamView(nodeId, ref result, stopAtImageCodec, outputHint, maxOutputSize: maxOutputSize, cancellable: cancellable)
        if not result.count
        {
            result.add(input)
        }

        return result
    }

    // Inflates independent, plain Flate streams before interpreting their joined program.
    // Small or unusually large chunks use the serial path to bound transient output storage.
    mtd tryDecodePageFlateStreams(contents: u32, owned: *Array!{u8})->bool
        where ends .nodes
    {
        const MinStreams = 8_u32
        if .isEncrypted
        {
            return false
        }

        let count     = .nodes[contents].values.count
        let allocator = Memory.workerAllocator()
        if count < 2 or
           count > Hardware.processorShare(MinStreams) or
           Swag.workerCount() < 2 or
           not allocator
        {
            return false
        }

        var chunks: Array!{PageFlateChunk}
        chunks.resize(count)
        for index in count
        {
            let id = .resolve(.nodes[contents].values[index])
            if id == InvalidNode or
               .nodes[id].kind != .Dictionary or
               .nodes[id].stream.count < 64 * 1024
            {
                return false
            }

            let chain = .readStreamFilters(id)
            if chain.count != 1 or
               chain.first != .Flate or
               .integer(.dict(.filterParameters(id, 0), "Predictor"), 1) > 1
            {
                return false
            }

            chunks[index].input = .nodes[id].stream
        }

        var outcome: Swag.Error
        catch
        {
            var tasks: Swag.TaskGroup
            for index in 1 until count
            {
                let chunk = ref chunks[index]
                tasks.spawn(func|chunk, allocator|() fail
                {
                    Memory.withAllocator(allocator)
                    {
                        try chunk.inflate()
                    }
                })
            }

            try chunks[0].inflate()
            try tasks.join()
        } into outcome

        if outcome.value()
        {
            // The serial reader retains its normal limits and reports the first bad stream.
            return false
        }

        var size = count
        for ref chunk in chunks[0 until count]
        {
            size += chunk.output.count
        }

        owned.reserve(size)
        for index in count
        {
            owned.add(chunks[index].output.toSlice())
            owned.add('\n')
        }

        return true
    }

    // Returns a slice of the input or the caller's decoded buffer. The buffer stays
    // empty when the payload can be borrowed from the document or active inline image.
    // A finite byte limit uses only raw or single-filter Flate streams.
    mtd decodeStreamView(nodeId: u32, owned: *Array!{u8}, stopAtImageCodec = false, outputHint = 0_u64, outputRows = 0_u64, maxOutputSize = Swag.U64.Max, cancellable = true)->[..] const u8 fail
        where ends .nodes
        where ends owned
    {
        try checkDecodeCancellation(cancellable)
        let id = .resolve(nodeId)
        if id == InvalidNode or .nodes[id].kind != .Dictionary
        {
            fail InvalidFormatError{"PDF stream dictionary is missing"}
        }

        var rest: Array!{StreamFilter}
        let chain = .readStreamFilters(id, ref rest)
        var count = chain.count
        if stopAtImageCodec and count and (rest.count ? rest.back() : chain.first) == .Image
        {
            count -= 1
        }

        // The initial payload lives with the document or active inline image.
        owned.clear()
        var input = .nodes[id].stream
        if maxOutputSize != Swag.U64.Max
        {
            if input.count > maxOutputSize
            {
                fail OverflowError{"PDF stream exceeds the configured byte limit"}
            }

            if chain.count > 1 or (chain.count == 1 and chain.first != .Flate)
            {
                fail UnsupportedFormatError{"Bounded PDF stream inspection supports raw and Flate data"}
            }
        }

        if .isEncrypted and
           .nodes[id].hasObjectNumber and
           .name(.dict(id, "Type")) != "XRef" and
           (.encryptMetadata or .name(.dict(id, "Type")) != "Metadata")
        {
            deref owned = #move try .decryptStream(id)
            input       = owned.toSlice()
        }

        for index in count
        {
            try checkDecodeCancellation(cancellable)
            let filter     = index ? rest[index - 1] : chain.first
            let parameters = .filterParameters(id, index)
            var decoded: Array!{u8}
            switch filter
            {
            case .Flate:
                let predictor = .integer(.dict(parameters, "Predictor"), 1)

                // Bound the provisional allocation by the stored data and a fixed ceiling.
                // PNG predictors have one extra filter byte per expected image row.
                let png = predictor >= 10 and predictor <= 15
                var reserve: u64
                if count == 1 and outputHint and (predictor <= 2 or png)
                {
                    const Ceiling = 16_777_216_u64
                    let limit = Math.min(input.count, Ceiling / 8) * 8
                    reserve = Math.min(outputHint, limit)
                    if png
                    {
                        reserve += Math.min(outputRows, limit - reserve)
                    }
                }

                var zlib: Compress.ZLib
                decoded = #move try zlib.decompress(input, hintSize: Math.min(reserve, maxOutputSize), maxOutputSize: maxOutputSize)
                if predictor > 1
                {
                    try .applyPredictor(ref decoded, parameters)
                }

            case .Lzw:
                let earlyChange = .integer(.dict(parameters, "EarlyChange"), 1) != 0
                decoded = #move try decodeLzw(input, earlyChange)
                if parameters != InvalidNode
                {
                    try .applyPredictor(ref decoded, parameters)
                }

            case .AsciiHex:
                decoded = #move try decodeAsciiHex(input)

            case .Ascii85:
                decoded = #move try decodeAscii85(input)

            case .RunLength:
                decoded = #move try decodeRunLength(input)

            case .CcittFax:
                var ccitt: Ccitt.Parameters
                ccitt.k         = .integer(.dict(parameters, "K"), 0)
                ccitt.columns   = .integer(.dict(parameters, "Columns"), 1728)
                ccitt.rows      = .integer(.dict(parameters, "Rows"), .integer(.dict(id, "Height"), 0))
                ccitt.blackIs1  = .boolean(.dict(parameters, "BlackIs1"), false)
                ccitt.byteAlign = .boolean(.dict(parameters, "EncodedByteAlign"), false)
                decoded         = #move try Ccitt.decodeFax(input, ccitt)

            case .Jbig2:
                var sharedBytes: Array!{u8}
                var globals:     [..] const u8 = []
                let shared = .dictRaw(parameters, "JBIG2Globals")
                if shared != InvalidNode
                {
                    globals = try .readJbig2Globals(shared, ref sharedBytes)
                }

                let width  = .integer(.dict(id, "Width"))
                let height = .integer(.dict(id, "Height"))
                decoded = #move try decodeJbig2Bitmap(input, width, height, globals)

            case .Crypt:
                continue

            default:
                fail UnsupportedFormatError{"PDF stream filter is not supported"}
            }

            owned.free()
            deref owned = #move decoded
            input       = owned.toSlice()
        }

        try checkDecodeCancellation(cancellable)
        return input
    }

    // Returns what can still be read of a stream that [[decodeStreamView]] fails on.
    //
    // Only a stream of one Flate filter without a predictor has such a start.
    mtd decodeStreamPrefix(nodeId: u32)->Array!{u8}
        where ends .nodes
    {
        const MaxPrefixBytes = 64 * 1024 * 1024
        let id = .resolve(nodeId)
        if id == InvalidNode or .nodes[id].kind != .Dictionary
        {
            return {}
        }

        let chain = .readStreamFilters(id)
        if chain.count != 1 or chain.first != .Flate or .integer(.dict(.filterParameters(id, 0), "Predictor"), 1) > 1
        {
            return {}
        }

        var input = .nodes[id].stream
        var plain: Array!{u8}
        if .isEncrypted and .nodes[id].hasObjectNumber
        {
            plain = #move catch .decryptStream(id) { return {} }
            input = plain.toSlice()
        }

        var zlib: Compress.ZLib
        return zlib.decompressPrefix(input, MaxPrefixBytes)
    }

    mtd applyPredictor(data: *Array!{u8}, parametersId: u32) fail
        where ends .nodes
        where ends data
    {
        let predictor = .integer(.dict(parametersId, "Predictor"), 1)
        if predictor <= 1
        {
            return
        }

        let colors  = .integer(.dict(parametersId, "Colors"), 1)
        let bits    = .integer(.dict(parametersId, "BitsPerComponent"), 8)
        let columns = .integer(.dict(parametersId, "Columns"), 1)
        if colors <= 0 or bits <= 0 or columns <= 0
        {
            fail InvalidFormatError{"PDF predictor has invalid dimensions"}
        }

        if bits != 1 and bits != 2 and bits != 4 and bits != 8 and bits != 16
        {
            fail UnsupportedFormatError{"PDF predictor bit depth is not supported"}
        }

        let components = cast(u64, colors)
        let width      = cast(u64, columns)
        let depth      = cast(u64, bits)
        if components > ((Swag.U64.Max - 7) / depth) / width
        {
            fail InvalidFormatError{"PDF predictor row dimensions are too large"}
        }

        let samples       = components * width
        let rowBytes      = (samples * depth + 7) / 8
        let bytesPerPixel = Math.max(1_u64, (components * depth + 7) / 8)
        if predictor == 2
        {
            if data.count % rowBytes
            {
                fail InvalidFormatError{"PDF TIFF predictor rows are truncated"}
            }

            restoreTiffPredictor(data.toSlice(), rowBytes, components, samples, depth)
            return
        }

        if predictor < 10 or predictor > 15
        {
            fail UnsupportedFormatError{"PDF stream predictor is not supported"}
        }

        let encodedRow = rowBytes + 1
        if data.count % encodedRow
        {
            fail InvalidFormatError{"PDF PNG predictor rows are truncated"}
        }

        if not data.count
        {
            return
        }

        let count = data.count / encodedRow * rowBytes

        // Bound the spare inflate capacity retained during pixel conversion.
        if data.capacity - count <= count / 2 and restorePdfUpInPlace(data, rowBytes)
        {
            return
        }

        var result: Array!{u8}
        result.reserve(count)
        let output = Swag.makeSlice(result.storage(), count)
        if not Pixel.Png.restorePredictorRows(data.toSlice(), output, rowBytes, bytesPerPixel)
        {
            fail InvalidFormatError{"PDF PNG predictor has an invalid filter"}
        }

        result.count = count
        data.free()
        deref data = #move result
    }
}
