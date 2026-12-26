//! Format: Graphics Interchange Format (GIF87a/GIF89a) decoder component.
//! Supported: Global/local palettes, transparency, interlacing, disposal, timing, loops, and sequential animation frames.
//! Not supported: Unknown extension labels and malformed or truncated sub-block streams.
//! Role: This file owns GIF LZW dictionary decoding.
//
// @LICENCE: LicenseRef-Public-Domain
// @ORIGIN: gifdec, https://github.com/lecram/gifdec
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /THIRDPARTY.md#gifdec

#global #[Swag.StrictSafety]
#global namespace Gif

using Swag, Core, Core.Errors

private
{
    const LzwDictionaryLimit  = 1 << 12
    const LzwPrefixMask       = LzwDictionaryLimit - 1
    const LzwSuffixMask       = 0xFF_u32
    const LzwPrefixShift      = 8
    const LzwLengthShift      = 20
    const LzwCopyPrefixLength = 8     // Eight bytes amortize the copy over dependent dictionary reads.
    const LzwNoLiteralPair    = 1_u32 << 16
}

private struct LzwBits
{
    bytes:     [..] const u8 = []
    cursor:    u64     // Next byte to read.
    blockEnd:  u64     // End of the current sub-block.
    bits:      u64
    available: s32
}

impl LzwBits
{
    #[Swag.Inline]
    mtd readKey(width: s32)->u16
    {
        while .available < width
        {
            if .cursor == .blockEnd
            {
                let length = .bytes[.cursor]
                if not length
                {
                    return LzwDictionaryLimit
                }

                .cursor   += 1
                .blockEnd = .cursor + length
            }

            // The sub-block scan already validated the byte ranges and terminator.
            if .blockEnd - .cursor >= 4
            {
                .bits      |= cast(u64, Slice.loadAt!{u32}(.bytes, .cursor)) << .available
                .cursor    += 4
                .available += 32
            }
            else
            {
                .bits      |= cast(u64, .bytes[.cursor]) << .available
                .cursor    += 1
                .available += 8
            }
        }

        let key = cast(u16, (.bits & ((1_u64 << width) - 1)))
        .bits      >>= width
        .available -= width
        return key
    }

    #[Swag.Inline]
    mtd readLiteralPair(width, clear: s32)->u32
    {
        let required = width * 2
        if not .prepareKeyPair(required)
        {
            return LzwNoLiteralPair
        }

        let mask   = (1_u64 << width) - 1
        let first  = .bits & mask
        let second = (.bits >> width) & mask
        if (first | second) >= cast(u64, clear)
        {
            return LzwNoLiteralPair
        }

        .bits      >>= required
        .available -= required
        return cast(u32, first | (second << 8))
    }

    #[Swag.Inline]
    mtd prepareKeyPair(required: s32)->bool
    {
        if .available >= required
        {
            return true
        }

        if .blockEnd - .cursor < 4
        {
            return false
        }

        .bits      |= cast(u64, Slice.loadAt!{u32}(.bytes, .cursor)) << .available
        .cursor    += 4
        .available += 32
        return true
    }
}

impl IndexedFrame
{
    func readImageData!{COPY_PREFIX: bool, FAST_LITERAL: bool}(frame: [..] u8, indexed: *const IndexedFrame) fail
    {
        let minKeySize = cast(s32, indexed.minKeySize)

        let frameSize = cast(u32, indexed.storedWidth) * indexed.storedHeight
        var bits      = LzwBits{bytes: indexed.data}

        let clear       = 1 << minKeySize
        let stop        = clear + 1
        let initKeySize = minKeySize + 1
        var keySize     = initKeySize
        var key         = bits.readKey(keySize)
        if key != clear
        {
            fail InvalidFormatError{"GIF LZW stream does not start with a clear code"}
        }

        // An entry stores an 8-bit suffix, a 12-bit prefix and a 12-bit length minus one.
        var entries: [LzwDictionaryLimit] u32
        const OffsetCount = COPY_PREFIX ? LzwDictionaryLimit : 1
        var prefixOffsets: [OffsetCount] u32
        #static if not FAST_LITERAL
        {
            for literal in Math.min(clear, 256)
            {
                entries[literal] = cast(u32, literal)
            }
        }

        var frameOffset = 0_u32
        var nextCode    = stop + 1
        var length      = 0_u32
        var first       = 0_u32
        for
        {
            var addedEntry = false
            if key == clear
            {
                keySize  = initKeySize
                nextCode = stop + 1
            }
            else if frameOffset < frameSize and nextCode < LzwDictionaryLimit
            {
                // If the next code names this new entry, its suffix is the previous string's first index.
                entries[nextCode & LzwPrefixMask] = (length << LzwLengthShift) | (cast(u32, key) << LzwPrefixShift) | first
                if COPY_PREFIX and length >= LzwCopyPrefixLength
                {
                    prefixOffsets[nextCode & (OffsetCount - 1)] = frameOffset - length
                }

                nextCode   += 1
                addedEntry = true
            }

            key = bits.readKey(keySize)
            if FAST_LITERAL and key < clear
            {
                if frameOffset >= frameSize
                {
                    fail InvalidFormatError{"GIF LZW data exceeds its frame"}
                }

                length = 1
                first  = cast(u32, key)
                frame[frameOffset] = cast(u8, key)
            }
            else
            {
                if key == clear
                {
                    continue
                }

                if key == stop or key == LzwDictionaryLimit
                {
                    break
                }

                if key >= nextCode
                {
                    fail InvalidFormatError{"GIF LZW code is outside its dictionary"}
                }

                // Code sizes above eight bits have literals that no palette can color.
                if key > 0xFF and key < clear
                {
                    fail InvalidFormatError{"GIF palette index is out of range"}
                }

                if frameOffset >= frameSize
                {
                    fail InvalidFormatError{"GIF LZW data exceeds its frame"}
                }

                var entry = entries[key & LzwPrefixMask]
                length = (entry >> LzwLengthShift) + 1
                if length > frameSize - frameOffset
                {
                    fail InvalidFormatError{"GIF LZW string exceeds its frame"}
                }

                if COPY_PREFIX and length > LzwCopyPrefixLength
                {
                    // The prefix was written before this string, with no overlap.
                    let prefix = frame[prefixOffsets[key & (OffsetCount - 1)] until prefixOffsets[key & (OffsetCount - 1)] + length - 1]
                    let target = frame[frameOffset until frameOffset + length]
                    Slice.copy(target[0 until length - 1], prefix)
                    first = prefix[0]
                    target[length - 1] = cast(u8, (entry & LzwSuffixMask))
                }
                else
                {
                    #static if FAST_LITERAL
                    {
                        // Finish the string by writing the literal prefix and the next suffix together.
                        let target = frame[frameOffset until frameOffset + length]
                        var place  = length - 1
                        var prefix = (entry >> LzwPrefixShift) & LzwPrefixMask
                        while prefix >= clear
                        {
                            target[place] = cast(u8, (entry & LzwSuffixMask))
                            place         -= 1
                            entry         = entries[prefix & LzwPrefixMask]
                            prefix        = (entry >> LzwPrefixShift) & LzwPrefixMask
                        }

                        let pair = prefix | ((entry & LzwSuffixMask) << 8)
                        Slice.storeAt(target, place - 1, cast(u16, pair))
                        first = prefix
                    }
                    else
                    {
                        let target = frame[frameOffset until frameOffset + length]
                        var place  = length - 1
                        while place
                        {
                            target[place] = cast(u8, (entry & LzwSuffixMask))
                            place         -= 1
                            entry         = entries[(entry >> LzwPrefixShift) & LzwPrefixMask]
                        }

                        first     = entry & LzwSuffixMask
                        target[0] = cast(u8, first)
                    }
                }
            }

            frameOffset += length
            if addedEntry and nextCode < LzwDictionaryLimit
            {
                if (nextCode & (nextCode - 1)) == 0 and frameOffset < frameSize
                {
                    keySize += 1
                }

                if key < nextCode - 1
                {
                    entries[(nextCode - 1) & LzwPrefixMask] = (entries[(nextCode - 1) & LzwPrefixMask] & ~LzwSuffixMask) | first
                }
            }

            #static if FAST_LITERAL
            {
                // Two more literals have fixed-width codes and append two one-byte prefixes.
                // Leave width changes and the end of the frame to the ordinary path.
                if key < clear and frameSize - frameOffset >= 2 and nextCode + 2 < (1 << keySize)
                {
                    let pair = bits.readLiteralPair(keySize, clear)
                    if pair != LzwNoLiteralPair
                    {
                        let a = pair & LzwSuffixMask
                        let b = pair >> 8
                        let lengthField = 1_u32 << LzwLengthShift
                        entries[nextCode & LzwPrefixMask]       = lengthField | (cast(u32, key) << LzwPrefixShift) | a
                        entries[(nextCode + 1) & LzwPrefixMask] = lengthField | (a << LzwPrefixShift) | b
                        Slice.storeAt(frame, frameOffset, cast(u16, pair))
                        key         = cast(u16, b)
                        first       = b
                        nextCode    += 2
                        frameOffset += 2
                    }
                }
            }
        }

        if frameOffset != frameSize
        {
            fail InvalidFormatError{"GIF LZW frame has too few pixels"}
        }

        if key != stop
        {
            fail InvalidFormatError{"GIF LZW stream needs an end code"}
        }
    }

    #[Swag.Inline]
    func packPhrase(data, length, suffix: u32)->u64
    {
        let payload = length < 4 ? data | (suffix << (length * 8)) : data
        return (cast(u64, payload) << 32) | (cast(u64, length) << 8) | suffix
    }

    func readPackedImageData(frame: [..] u8, indexed: *const IndexedFrame) fail
    {
        let minKeySize = cast(s32, indexed.minKeySize)

        let frameSize = cast(u32, indexed.storedWidth) * indexed.storedHeight

        var bits = LzwBits{bytes: indexed.data}

        let clear       = 1 << minKeySize
        let stop        = clear + 1
        let initKeySize = minKeySize + 1
        var keySize     = initKeySize
        var key         = bits.readKey(keySize)
        if key != clear
        {
            fail InvalidFormatError{"GIF LZW stream does not start with a clear code"}
        }

        // The low word stores the prefix length and suffix index. The high word stores
        // whole phrases up to four bytes and the output offset of longer prefixes.
        var entries: [LzwDictionaryLimit] u64
        for literal in clear
        {
            entries[literal] = cast(u64, literal) << 32
        }

        // A sentinel length keeps control codes out of the short-phrase path.
        entries[clear] = 4_u64 << 8
        entries[stop]  = entries[clear]
        var frameOffset    = 0_u32
        var nextCode       = stop + 1
        var widthLimit     = 1 << keySize
        var previousLength = 0_u32
        var previousData   = 0_u32
        var previousFirst  = 0_u32
        for
        {
            let required = keySize * 2
            if previousLength and
               nextCode + 2 < widthLimit and
               frameSize - frameOffset >= 8 and
               bits.prepareKeyPair(required)
            {
                let mask     = widthLimit - 1
                let packed   = cast #wrap(u32, bits.bits)
                let leftKey  = packed & mask
                let rightKey = (packed >> keySize) & mask
                if Math.max(leftKey, rightKey) < nextCode
                {
                    let left  = entries[leftKey & LzwPrefixMask]
                    let right = entries[rightKey & LzwPrefixMask]
                    if ((left | right) >> 8) & LzwPrefixMask < 4
                    {
                        let leftLength   = cast(u32, (left >> 8) & LzwPrefixMask) + 1
                        let rightLength  = cast(u32, (right >> 8) & LzwPrefixMask) + 1
                        let leftPayload  = cast(u32, left >> 32)
                        let rightPayload = cast(u32, right >> 32)
                        let leftData     = leftLength < 4 ? leftPayload : frameOffset
                        let middle       = frameOffset + leftLength
                        let rightFirst   = rightPayload & 255
                        let output       = frame[frameOffset until frameOffset + 8]
                        Slice.storeAt(output, 0, leftPayload)
                        Slice.storeAt(frame, middle, rightPayload)
                        entries[nextCode & LzwPrefixMask]       = packPhrase(previousData, previousLength, leftPayload & 255)
                        entries[(nextCode + 1) & LzwPrefixMask] = packPhrase(leftData, leftLength, rightFirst)
                        previousData                            = rightLength < 4 ? rightPayload : middle
                        previousFirst                           = rightFirst
                        previousLength                          = rightLength
                        frameOffset                             = middle + rightLength
                        nextCode                                += 2
                        bits.bits                               >>= required
                        bits.available                          -= required
                        continue
                    }
                }
            }

            key = bits.readKey(keySize)
            if key == clear
            {
                keySize        = initKeySize
                nextCode       = stop + 1
                widthLimit     = 1 << keySize
                previousLength = 0
                continue
            }

            if key == stop or key == LzwDictionaryLimit
            {
                break
            }

            let canAdd  = previousLength != 0 and nextCode < LzwDictionaryLimit and frameOffset < frameSize
            var length  = 1_u32
            var first   = cast(u32, key)
            var payload = first
            if key < clear
            {
                if frameOffset >= frameSize
                {
                    fail InvalidFormatError{"GIF LZW data exceeds its frame"}
                }

                frame[frameOffset] = cast(u8, first)
            }
            else
            {
                var entry: u64
                if key < nextCode
                {
                    entry = entries[key & LzwPrefixMask]
                }
                else if key == nextCode and canAdd
                {
                    entry = packPhrase(previousData, previousLength, previousFirst)
                }
                else
                {
                    fail InvalidFormatError{"GIF LZW code is outside its dictionary"}
                }

                if frameOffset >= frameSize
                {
                    fail InvalidFormatError{"GIF LZW data exceeds its frame"}
                }

                let prefixLength = cast(u32, (entry >> 8) & LzwPrefixMask)
                length = prefixLength + 1
                if length > frameSize - frameOffset
                {
                    fail InvalidFormatError{"GIF LZW string exceeds its frame"}
                }

                payload = cast(u32, entry >> 32)
                if length <= 4
                {
                    Slice.storeAt(frame, frameOffset, payload)
                    first = payload & 0xFF
                }
                else
                {
                    // A long prefix already exists in the output before this phrase.
                    let prefix = frame[payload until payload + prefixLength]
                    let target = frame[frameOffset until frameOffset + length]
                    Slice.copy(target[0 until prefixLength], prefix)
                    first = prefix[0]
                    target[prefixLength] = cast #wrap(u8, entry)
                }
            }

            if canAdd
            {
                entries[nextCode & LzwPrefixMask] = packPhrase(previousData, previousLength, first)
                nextCode += 1
                if nextCode == widthLimit and
                   nextCode < LzwDictionaryLimit and
                   length < frameSize - frameOffset
                {
                    keySize    += 1
                    widthLimit <<= 1
                }
            }

            previousData   = length < 4 ? payload : frameOffset
            previousFirst  = first
            previousLength = length
            frameOffset    += length
        }

        if frameOffset != frameSize
        {
            fail InvalidFormatError{"GIF LZW frame has too few pixels"}
        }

        if key != stop
        {
            fail InvalidFormatError{"GIF LZW stream needs an end code"}
        }
    }

    // Decodes the stored indices into the first bytes of `frame`.
    //
    // A packed word may extend past the end of the final one- to three-byte phrase, so `frame` has three bytes more.
    func decodeIndices(frame: [..] u8, indexed: *const IndexedFrame) fail
    {
        switch indexed.lzwMode
        {
        case .PackedPhrases: try IndexedFrame.readPackedImageData(frame, indexed)
        case .CopyPrefixes:  try IndexedFrame.readImageData!{true, false}(frame, indexed)
        case .DenseLiterals: try IndexedFrame.readImageData!{false, true}(frame, indexed)
        }
    }

    // Returns the indices of `frame` that lie on the canvas, in row order.
    func clipIndices(frame: [..] const u8, indexed: *const IndexedFrame)->Array!{u8}
    {
        let width        = cast(u64, indexed.width)
        let height       = cast(s32, indexed.height)
        let storedWidth  = cast(u64, indexed.storedWidth)
        let storedHeight = cast(s32, indexed.storedHeight)
        var clipped: #returntype
        clipped.resize(width * cast(u64, height))
        for encodedRow in storedHeight
        {
            let row = indexed.interlaced ? IndexedFrame.interlacedLineIndex(storedHeight, encodedRow) : encodedRow
            if row < height
            {
                Slice.copy(clipped[cast(u64, row) * width until cast(u64, row + 1) * width], frame[cast(u64, encodedRow) * storedWidth until cast(u64, encodedRow) * storedWidth + width])
            }
        }

        return clipped
    }
}
