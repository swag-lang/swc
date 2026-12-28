//! Format: Joint Photographic Experts Group (JPEG) decoder component.
//! Supported: Sequential, progressive and lossless grayscale, YCbCr, RGB, and CMYK or YCCK images.
//! Not supported: Arithmetic-coded lossless and hierarchical JPEG, and unsupported chroma sampling layouts.
//! Role: This file owns buffered bit reads, byte stuffing, marker traversal, and marker payload parsing.
//
#global namespace Jpg

using Swag, Core, Core.Errors, Core.Math

impl Decoder
{
    #[Discardable]
    mtd getBits1(numBits: s32)->u32
    {
        let i = .bitBuf >> cast(u32, (16 - numBits)) & ((1_u32 << cast(u32, numBits)) - 1)
        .lastBitsSynthetic = ((.bitSyntheticMask >> cast(u32, (16 - numBits))) & ((1_u32 << cast(u32, numBits)) - 1)) != 0
        .bitsLeft -= numBits
        if .bitsLeft <= 0
        {
            let shift = cast(u32, (numBits + .bitsLeft))
            .bitBuf = rol(.bitBuf, shift)
            .bitSyntheticMask = rol(.bitSyntheticMask, shift)
            let c1          = .getChar()
            let c1Synthetic = .lastCharSynthetic
            let c2          = .getChar()
            let c2Synthetic = .lastCharSynthetic

            .bitBuf = (.bitBuf & 0xFFFF) | (cast(u32, c1) << 24) | (cast(u32, c2) << 16)
            .bitSyntheticMask = (.bitSyntheticMask & 0xFFFF) |
                                (c1Synthetic ? 0xFF000000_u32 : 0) |
                                (c2Synthetic ? 0x00FF0000_u32 : 0)
            let refillShift = cast(u32, -.bitsLeft)
            .bitBuf           = rol(.bitBuf, refillShift)
            .bitSyntheticMask = rol(.bitSyntheticMask, refillShift)
            .bitsLeft         += 16
        }
        else
        {
            .bitBuf = rol(.bitBuf, cast(u32, numBits))
            .bitSyntheticMask = rol(.bitSyntheticMask, cast(u32, numBits))
        }

        return i
    }

    // A marker read starts from the byte stream, with provenance for its own lookahead.
    mtd primeMarkerBits()
    {
        .bitSyntheticMask = 0
        .bitsLeft         = 16
        .getBits1(16)
        .getBits1(16)
    }

    // The next bit is always in the high lane. Keep sixteen bits available for the next code.
    #[Swag.Inline]
    mtd skipEntropyBits(count: s32)
    {
        .entropyBits  <<= count
        .entropyCount -= count
        if .entropyCount < 16
        {
            .refillEntropyBits()
        }
    }

    #[Swag.Inline]
    mtd readEntropyBits(count: s32)->u32
    {
        let bits = cast(u32, .entropyBits >> (64 - count))
        .skipEntropyBits(count)
        return bits
    }

    mtd primeEntropyBits()
    {
        .entropyBits  = 0
        .entropyCount = 0
        .refillEntropyBits()
    }

    #[Swag.NoInline]
    private mtd refillEntropyBits()
    {
        if .progressiveFlag and .inBufLeft >= 8
        {
            let word = deref cast([*] const u64, unwrap .inBufOfs) & 0x0000_FFFF_FFFF_FFFF_u64
            let low  = word & 0x7F7F_7F7F_7F7F_7F7F_u64

            // Read six entropy bytes at once without crossing a marker or stuffed byte.
            if ((low + 0x0101_0101_0101_0101_u64) & word & 0x8080_8080_8080_8080_u64) == 0
            {
                .inBufOfs     += 6
                .inBufLeft    -= 6
                .entropyBits  |= Math.bigEndianToNative(word) >> .entropyCount
                .entropyCount += 48
                return
            }
        }

        .entropyBits  |= cast(u64, .readEntropyWord()) << (32 - .entropyCount)
        .entropyCount += 32
    }

    #[Swag.NoInline]
    mtd readBaselineEntropyWord()->u32 => .readEntropyWord()

    #[Swag.Inline]
    private mtd readEntropyWord()->u32
    {
        let input = unwrap .inBufOfs
        var word: u32
        if .inBufLeft >= 4
        {
            word = deref cast([*] const u32, input)

            // Adding one to each low seven-bit field identifies bytes whose low bits are all
            // set. A set high bit then identifies 0xFF, which must go through the marker reader.
            let lowBits = word & 0x7F7F7F7F_u32
            if ((lowBits + 0x01010101_u32) & word & 0x80808080_u32) == 0
            {
                .inBufOfs  += 4
                .inBufLeft -= 4
                return Math.bigEndianToNative(word)
            }
        }

        word = .getOctet()
        for _ in 3
        {
            word = (word << 8) | .getOctet()
        }

        return word
    }

    mtd getOctet()->u8
    {
        var paddingFlag: bool
        var c = .getChar(ref paddingFlag)
        if c == 0xFF
        {
            if paddingFlag
            {
                return 0xFF
            }

            c = .getChar(ref paddingFlag)
            if paddingFlag
            {
                .stuffChar(0xFF)
                return 0xFF
            }

            if c == 0x00
            {
                return 0xFF
            }

            .stuffChar(cast(u8, c))
            .stuffChar(0xFF)
            return 0xFF
        }

        return cast(u8, c)
    }

    mtd getChar(paddingFlag: *bool)->u32
    {
        if not .inBufLeft
        {
            .prepareInBuffer()
            if not .inBufLeft
            {
                deref paddingFlag  = true
                .lastCharSynthetic = true
                let t = .temFlag
                .temFlag ^= 1
                if t
                {
                    return 0xD9
                }

                return 0xFF
            }
        }

        deref paddingFlag  = false
        .lastCharSynthetic = false
        let inBufOfs = unwrap .inBufOfs
        let c        = deref inBufOfs
        .inBufOfs  += 1
        .inBufLeft -= 1
        return c
    }

    mtd getChar()->u32
    {
        if not .inBufLeft
        {
            .prepareInBuffer()
            if not .inBufLeft
            {
                .lastCharSynthetic = true
                let t = .temFlag
                .temFlag ^= 1
                if t
                {
                    return 0xD9
                }

                return 0xFF
            }
        }

        let inBufOfs = unwrap .inBufOfs
        let c        = inBufOfs[0]
        .lastCharSynthetic = false
        .inBufOfs          += 1
        .inBufLeft         -= 1
        return c
    }

    mtd nextMarker()->Marker
    {
        var c: u32
        var prefixSynthetic = false

        var bytes = 0
        while not c
        {
            while c != 0xFF
            {
                bytes += 1
                c     = .getBits1(8)
            }

            prefixSynthetic = .lastBitsSynthetic

            while c == 0xFF
            {
                c = .getBits1(8)
                if c == 0xFF
                {
                    prefixSynthetic = .lastBitsSynthetic
                }
            }
        }

        .lastMarkerSynthetic = prefixSynthetic or .lastBitsSynthetic
        return cast(Marker, c)
    }

    #[Discardable]
    mtd processMarkers()->Marker fail
        where ends .metadata
    {
        for
        {
            let c = .nextMarker()
            switch c
            {
            case .M_SOF0, .M_SOF1, .M_SOF2, .M_SOF3, .M_SOF5, .M_SOF6, .M_SOF7, .M_SOF9, .M_SOF10,
                 .M_SOF11, .M_SOF13, .M_SOF14, .M_SOF15, .M_SOF55, .M_SOI, .M_EOI, .M_SOS:
                return c

            case .M_JPG, .M_RST0, .M_RST1, .M_RST2, .M_RST3,
                 .M_RST4, .M_RST5, .M_RST6, .M_RST7, .M_TEM:
                fail InvalidFormatError{"unexpected marker"}

            case .M_DAC:
                try .readDacMarker()

            case .M_DHT:
                try .readDhtMarker()

            case .M_DQT:
                try .readDqtMarker()

            case .M_DRI:
                try .readDriMarker()

            default:
                if c == .M_COM and .decOptions.decodeMetadata
                {
                    try .readComment()
                }
                else if cast(u32, c) >= cast(u32, M_APP0) and cast(u32, c) <= cast(u32, M_APP15)
                {
                    try .readAppMarker(c)
                }
                else
                {
                    try .readVariableMarker(c)
                }
            }
        }

        return Marker.M_ERROR
    }

    // Keeps a comment under the name that PNG gives it.
    mtd readComment() fail
        where ends .metadata
    {
        var left = .getBits1(16)
        if left < 2
        {
            fail InvalidFormatError{"bad marker"}
        }

        left -= 2
        var record: ImageMetadata
        record.tag = "Comment"
        record.value.reserve(left)
        while left
        {
            record.value.add(cast(u8, .getBits1(8)))
            left -= 1
        }

        .metadata.add(#move record)
    }

    mtd readVariableMarker(_: Marker) fail
    {
        var left = .getBits1(16)
        if left < 2
        {
            fail InvalidFormatError{"bad variable marker"}
        }

        left -= 2

        Swag.assert(not .acceptMetadata)
        while left
        {
            .getBits1(8)
            left -= 1
        }
    }

    // Marker lookahead holds two whole bytes and the remainder of its current word.
    // A fully available payload can be read directly without walking those bits one at a time.
    mtd takeMarkerPayload(count: u32)->maybe [..] const u8
    {
        if .streamLen > InBufSize
        {
            return null
        }

        let buffered = 2 + .bitsLeft / 8
        let offset   = .streamSeek - .inBufLeft - buffered

        // Preserve whether the next marker byte is the first or second byte of a word.
        let preceding = ((.bitsLeft / 8 + cast(s32, count & 1)) & 1)
        let skipped   = cast(s32, count) - buffered - preceding
        if skipped < 0 or
           skipped > .inBufLeft or
           .bitSyntheticMask or
           offset < 0 or
           count > .streamLen - offset
        {
            return null
        }

        let payload = Swag.makeSlice(unwrap .stream + offset, count)
        .inBufOfs  += skipped
        .inBufLeft -= skipped

        .primeMarkerBits()
        if preceding
        {
            .getBits1(8)
        }

        return payload
    }

    mtd readMarkerBytes(destination: [*] u8, amount: u32)
    {
        let payload = .takeMarkerPayload(amount)
        if payload
        {
            Memory.copy(destination, payload.buffer, payload.count)
        }
        else
        {
            for offset in amount
            {
                destination[offset] = cast(u8, .getBits1(8))
            }
        }
    }

    mtd readDhtMarker() fail
    {
        var huffNumt: [17] u8
        var huffValt: [256] u8

        var left = .getBits1(16)
        if left < 2
        {
            fail InvalidFormatError{"bad dht marker"}
        }

        left -= 2

        while left
        {
            var index = .getBits1(8)
            var count = 0
            huffNumt[0] = 0
            .readMarkerBytes(ref huffNumt[1], 16)

            // More codes than a length can hold would fill the lookup tables past their end.
            var available = 1_s32
            for i in 1 to 16
            {
                count     += huffNumt[i]
                available = available * 2 - huffNumt[i]
                if available < 0
                {
                    fail InvalidFormatError{"JPEG Huffman table has too many codes"}
                }
            }

            if count > 255
            {
                fail InvalidFormatError{"bad dht counts"}
            }

            let size = 1 + 16 + count
            if left < size
            {
                fail InvalidFormatError{"bad dht marker"}
            }

            left -= size
            let tableClass = index >> 4
            let tableId    = index & 0x0F
            if tableClass > 1 or tableId >= (MaxHuffTables >> 1)
            {
                fail InvalidFormatError{"JPEG Huffman table class or identifier is invalid"}
            }

            .readMarkerBytes(huffValt, cast(u32, count))
            if tableClass == 0
            {
                for i in count where huffValt[i] > MaxLosslessCategory
                {
                    fail InvalidFormatError{"invalid JPEG DC Huffman symbol"}
                }
            }

            index = tableId + tableClass * (MaxHuffTables >> 1)
            .h[index].ready = false

            .huffNum[index].resize(17)
            .huffVal[index].resize(256)
            Memory.copy(.huffNum[index].storage(), huffNumt, 17)
            Memory.copy(.huffVal[index].storage(), huffValt, 256)
        }
    }

    mtd readDqtMarker() fail
    {
        var left = .getBits1(16)
        if left < 2
        {
            fail InvalidFormatError{"bad dqt marker"}
        }

        left -= 2

        while left
        {
            var n    = .getBits1(8)
            let prec = n >> 4
            n &= 0x0F
            if n >= MaxQuantTables
            {
                fail InvalidFormatError{"bad dqt table"}
            }

            .quant[n].resize(64)
            let qbuf   = .quant[n].storage()
            let bytes  = prec ? 128_u32 : 64
            let values = left > bytes ? .takeMarkerPayload(bytes) : null
            if values
            {
                let input = values.buffer
                if prec
                {
                    let words = cast([*] const u16, input)
                    for group in 8
                    {
                        let weights = Math.byteSwap(Math.Simd.load(words + group * 8))
                        Math.Simd.store(qbuf + group * 8, cast #bit(Math.Simd.S16x8, weights))
                    }
                }
                else
                {
                    for group in 4
                    {
                        let weights = Math.Simd.load(input + group * 16)
                        Math.Simd.store(qbuf + group * 16, cast #bit(Math.Simd.S16x8, Math.Simd.widenLow(weights)))
                        Math.Simd.store(qbuf + group * 16 + 8, cast #bit(Math.Simd.S16x8, Math.Simd.widenHigh(weights)))
                    }
                }
            }
            else
            {
                for i in 64
                {
                    var value = .getBits1(8)
                    if prec
                    {
                        value = (value << 8) + .getBits1(8)
                    }

                    qbuf[i] = cast #wrap(s16, value)
                }
            }

            if left <= bytes
            {
                fail InvalidFormatError{"bad dqt length"}
            }

            left -= bytes + 1
        }
    }

    mtd readDriMarker() fail
    {
        if .getBits1(16) != 4
        {
            fail InvalidFormatError{"bad dri length"}
        }

        .restartInterval = .getBits1(16)
    }

    mtd readSofMarker() fail
    {
        let left = .getBits1(16)
        .precision = .getBits1(8)
        if .losslessFlag ? .precision < 2 or .precision > 16 : .precision != 8 and .precision != 12
        {
            fail InvalidFormatError{"bad precision"}
        }

        // Only the coefficients of an image hold samples of twelve bits.
        if .precision == 12 and not .losslessFlag and not .progressiveFlag
        {
            .progressiveFlag = true
            .sequentialFlag  = true
        }

        .imageSizeY = .getBits1(16)
        .imageSizeX = .getBits1(16)

        if .imageSizeY == 0
        {
            fail InvalidFormatError{"bad height"}
        }

        if .imageSizeX == 0
        {
            fail InvalidFormatError{"bad width"}
        }

        .compsInFrame = .getBits1(8)
        if .compsInFrame > MaxComponents
        {
            fail InvalidFormatError{"too many components"}
        }

        if left != (.compsInFrame * 3 + 8)
        {
            fail InvalidFormatError{"bad sof length"}
        }

        for i in .compsInFrame
        {
            .compIdent[i] = .getBits1(8)
            for prior in i
            {
                if .compIdent[prior] == .compIdent[i]
                {
                    fail InvalidFormatError{"JPEG frame component identifiers are duplicated"}
                }
            }

            .compSampH[i] = .getBits1(4)
            .compSampV[i] = .getBits1(4)
            .compQuant[i] = .getBits1(8)
            if .compSampH[i] < 1 or .compSampH[i] > 4 or .compSampV[i] < 1 or .compSampV[i] > 4
            {
                fail InvalidFormatError{"JPEG component sampling factors accept values from 1 through 4"}
            }

            if .compQuant[i] >= MaxQuantTables
            {
                fail InvalidFormatError{"JPEG component selects an invalid quantization table"}
            }
        }
    }

    mtd readAppMarker(marker: Marker) fail
        where ends .metadata
    {
        var left = .getBits1(16)
        if left < 2
        {
            fail InvalidFormatError{"Bad app marker"}
        }

        left -= 2

        var prefix:      [12] u8
        var prefixCount: u32
        var inValue = false

        // The colors of inks need their profile, whether or not the caller wants the records.
        let keepsRecord = .decOptions.decodeMetadata or (.decOptions.decodePixels and cast(u32, marker) == cast(u32, Marker.M_APP0) + 2)
        var meta: ImageMetadata
        meta.signature = cast(u32, marker) - cast(u32, Marker.M_APP0)

        // Marker lookahead keeps two bytes plus the remainder of its current word.
        let offset = .streamSeek - .inBufLeft - 2 - .bitsLeft / 8
        if left >= 256 and not .bitSyntheticMask and offset >= 0 and left <= .streamLen - offset
        {
            let payload = Swag.makeSlice(unwrap .stream + offset, left)
            prefixCount = cast(u32, Math.min(payload.count, prefix.count))
            Memory.copy(prefix, payload.buffer, prefixCount)

            if keepsRecord
            {
                let separator = Slice.findLinear(payload, 0_u8)
                if separator < left
                {
                    meta.tag.add(payload[until separator])
                    meta.value.add(payload[separator + 1 to])
                }
                else
                {
                    meta.tag.add(payload)
                }
            }

            .streamSeek     = offset + cast(s32, left)
            .totalBytesRead = .streamSeek
            .eofReached     = 0
            .prepareInBuffer()
            .primeMarkerBits()
        }
        else
        {
            while left
            {
                let c = cast(u8, .getBits1(8))
                left -= 1

                if prefixCount < prefix.count
                {
                    prefix[prefixCount] = c
                    prefixCount         += 1
                }

                if keepsRecord
                {
                    if not inValue and c == 0
                    {
                        inValue = true
                    }
                    else if inValue
                    {
                        meta.value.add(c)
                    }
                    else
                    {
                        meta.tag.add(c)
                    }
                }
            }
        }

        if marker == .M_APP0 and
           prefixCount >= 5 and
           prefix[0] == 'J' and
           prefix[1] == 'F' and
           prefix[2] == 'I' and
           prefix[3] == 'F' and
           prefix[4] == 0
        {
            .hasJfifMarker = true
        }

        if cast(u32, marker) == cast(u32, Marker.M_APP0) + 14 and
           prefixCount == prefix.count and
           prefix[0] == 'A' and
           prefix[1] == 'd' and
           prefix[2] == 'o' and
           prefix[3] == 'b' and
           prefix[4] == 'e'
        {
            .hasAdobeMarker = true
            .adobeTransform = prefix[11]
        }

        if keepsRecord
        {
            .metadata.add(meta)
        }
    }

    mtd readSosMarker() fail
    {
        var left = .getBits1(16)
        let n    = .getBits1(8)
        .compsInScan = n
        left         -= 3

        if (left != (n * 2 + 3)) or (n < 1) or (n > MaxCompsInScan)
        {
            fail InvalidFormatError{"bad sos length"}
        }

        for i in n
        {
            let cc = .getBits1(8)
            let c  = .getBits1(8)
            left -= 2

            var ci = 0
            while ci < .compsInFrame
            {
                if cc == .compIdent[ci]
                {
                    break
                }

                ci += 1
            }

            if ci >= .compsInFrame
            {
                fail InvalidFormatError{"bad sos comp id"}
            }

            for prior in i
            {
                if .compList[prior] == cast(u32, ci)
                {
                    fail InvalidFormatError{"JPEG scan component identifiers are duplicated"}
                }
            }

            let dcTable = (c >> 4) & 15
            let acTable = c & 15
            if dcTable >= (MaxHuffTables >> 1) or acTable >= (MaxHuffTables >> 1)
            {
                fail InvalidFormatError{"JPEG scan Huffman table identifiers must be from 0 through 3"}
            }

            .compList[i]   = ci
            .compDcTab[ci] = dcTable
            .compAcTab[ci] = acTable + (MaxHuffTables >> 1)
        }

        .spectralStart  = .getBits1(8)
        .spectralEnd    = .getBits1(8)
        .successiveHigh = .getBits1(4)
        .successiveLow  = .getBits1(4)

        if .losslessFlag
        {
            // The fields hold a predictor and a point transform.
        }
        else if not .progressiveFlag or .sequentialFlag
        {
            .spectralStart  = 0
            .spectralEnd    = 63
            .successiveHigh = 0
            .successiveLow  = 0
        }

        left -= 3
        while left
        {
            .getBits1(8)
            left -= 1
        }
    }

    mtd locateSosMarker()->bool fail
        where ends .metadata
    {
        let c = try .processMarkers()
        if c == .M_EOI
        {
            return false
        }
        else if c != .M_SOS
        {
            fail InvalidFormatError{"unexpected marker"}
        }

        try .readSosMarker()
        return true
    }

    mtd locateSoiMarker() fail
    {
        var lastRune = .getBits1(8)
        var thisChar = .getBits1(8)
        if (lastRune == 0xFF) and (thisChar == Marker.M_SOI)
        {
            return
        }

        var bytesLeft = 512
        for
        {
            bytesLeft -= 1
            if bytesLeft == 0
            {
                fail InvalidFormatError{"not a jpeg"}
            }

            lastRune = thisChar
            thisChar = .getBits1(8)
            if (lastRune == 0xFF) and (thisChar == Marker.M_SOI)
            {
                break
            }
        }

        thisChar = (.bitBuf >> 8) & 0xFF
        if thisChar != 0xFF
        {
            fail InvalidFormatError{"not a jpeg"}
        }
    }

    mtd locateSofMarker() fail
        where ends .metadata
    {
        try .locateSoiMarker()
        let c = try .processMarkers()
        switch c
        {
        case .M_SOF2:
            .progressiveFlag = true
            try .readSofMarker()

        case .M_SOF0, .M_SOF1:
            try .readSofMarker()

        case .M_SOF3:
            .losslessFlag = true
            try .readSofMarker()

        // Arithmetic scans always fill the coefficients of the image first.
        case .M_SOF9, .M_SOF10:
            .progressiveFlag = true
            .arithmeticFlag  = true
            .sequentialFlag  = c == .M_SOF9
            try .readSofMarker()

        case .M_SOF55:
            fail UnsupportedFormatError{"JPEG-LS compression is not supported"}

        default:
            fail UnsupportedFormatError{"unsupported marker"}
        }
    }

    func memset16(p: [*] void, c: u16, n: u32)
    {
        var ps = cast([*] u16, p)
        for _ in n
        {
            deref ps = c
            ps       += 1
        }
    }

    mtd prepareInBuffer()
    {
        let start = cast([*] u8, ref .inBuf[PushbackBytes])
        .inBufLeft = 0
        .inBufOfs  = start
        if .eofReached
        {
            return
        }

        for
        {
            var size = InBufSize - .inBufLeft
            if size + .streamSeek > .streamLen
            {
                size        = .streamLen - .streamSeek
                .eofReached = 1
            }

            let bytesRead = size
            if size
            {
                Memory.copy(start + .inBufLeft, unwrap .stream + .streamSeek, cast(u64, size))
            }

            .streamSeek += size
            .inBufLeft  += bytesRead
            if .inBufLeft >= InBufSize or .eofReached
            {
                break
            }
        }

        .totalBytesRead += .inBufLeft
        memset16(start + .inBufLeft, 0xD9FF, 64)
    }
}
