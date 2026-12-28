//! Format: Portable Network Graphics (PNG) decoder component.
//! Supported: Standard grayscale, true-color, indexed, grayscale-alpha, and true-color-alpha images, including Adam7 and supported metadata. Apple CgBI 8-bit BGR and BGRA stills also decode.
//! Not supported: Unknown critical chunks and images requiring more than 2 GiB of decoded storage.
//!                An animation whose chunks are damaged is dropped, and the default picture remains.
//! Role: This file owns PNG chunk parsing, validation, and top-level decoding.
//
// @LICENCE: Zlib
// @ORIGIN: Odin PNG decoder, https://github.com/odin-lang/Odin/blob/master/core/image/png/png.odin
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /THIRDPARTY.md#odin

#global #[Swag.StrictSafety]
#global namespace Png

using Swag, Core, Core.Errors

private
{
    // The types of chunks that the reader knows, in the byte order of the file.
    namespace ChunkType
    {
        const ACTL = 0x4C546361_u32
        const FCTL = 0x4C546366_u32
        const FDAT = 0x54416466_u32
        const IHDR = Swag.byteSwap('I'_u32 << 24 | 'H'_u32 << 16 | 'D'_u32 << 8 | 'R'_u32)
        const PLTE = Swag.byteSwap('P'_u32 << 24 | 'L'_u32 << 16 | 'T'_u32 << 8 | 'E'_u32)
        const BKGD = Swag.byteSwap('b'_u32 << 24 | 'K'_u32 << 16 | 'G'_u32 << 8 | 'D'_u32)
        const TRNS = Swag.byteSwap('t'_u32 << 24 | 'R'_u32 << 16 | 'N'_u32 << 8 | 'S'_u32)
        const IDAT = Swag.byteSwap('I'_u32 << 24 | 'D'_u32 << 16 | 'A'_u32 << 8 | 'T'_u32)
        const ITXt = Swag.byteSwap('i'_u32 << 24 | 'T'_u32 << 16 | 'X'_u32 << 8 | 't'_u32)
        const TEXt = Swag.byteSwap('t'_u32 << 24 | 'E'_u32 << 16 | 'X'_u32 << 8 | 't'_u32)
        const ZTXt = Swag.byteSwap('z'_u32 << 24 | 'T'_u32 << 16 | 'X'_u32 << 8 | 't'_u32)
        const ICCP = Swag.byteSwap('i'_u32 << 24 | 'C'_u32 << 16 | 'C'_u32 << 8 | 'P'_u32)
        const PHYs = Swag.byteSwap('p'_u32 << 24 | 'H'_u32 << 16 | 'Y'_u32 << 8 | 's'_u32)
        const GAMA = Swag.byteSwap('g'_u32 << 24 | 'A'_u32 << 16 | 'M'_u32 << 8 | 'A'_u32)
        const TIME = Swag.byteSwap('t'_u32 << 24 | 'I'_u32 << 16 | 'M'_u32 << 8 | 'E'_u32)
        const SPLT = Swag.byteSwap('s'_u32 << 24 | 'P'_u32 << 16 | 'L'_u32 << 8 | 'T'_u32)
        const SRGB = Swag.byteSwap('s'_u32 << 24 | 'R'_u32 << 16 | 'G'_u32 << 8 | 'B'_u32)
        const HIST = Swag.byteSwap('h'_u32 << 24 | 'I'_u32 << 16 | 'S'_u32 << 8 | 'T'_u32)
        const CHRM = Swag.byteSwap('c'_u32 << 24 | 'H'_u32 << 16 | 'R'_u32 << 8 | 'M'_u32)
        const SBIT = Swag.byteSwap('s'_u32 << 24 | 'B'_u32 << 16 | 'I'_u32 << 8 | 'T'_u32)
        const EXIf = Swag.byteSwap('e'_u32 << 24 | 'X'_u32 << 16 | 'I'_u32 << 8 | 'f'_u32)
        const IEND = Swag.byteSwap('I'_u32 << 24 | 'E'_u32 << 16 | 'N'_u32 << 8 | 'D'_u32)
        const IDOT = Swag.byteSwap('i'_u32 << 24 | 'D'_u32 << 16 | 'O'_u32 << 8 | 'T'_u32)
        const CGBI = Swag.byteSwap('C'_u32 << 24 | 'g'_u32 << 16 | 'B'_u32 << 8 | 'I'_u32)
    }

    internal const Adam7OrigX:    [?] s64 = [0, 4, 0, 2, 0, 1, 0]
    internal const Adam7OrigY:    [?] s64 = [0, 0, 4, 0, 2, 0, 1]
    internal const Adam7SpacingX: [?] s64 = [8, 8, 4, 4, 2, 2, 1]
    internal const Adam7SpacingY: [?] s64 = [8, 8, 8, 4, 4, 2, 2]

    struct ChunkHeader
    {
        length: u32
        type:   u32
    }

    enum InterlaceMethod: u8
    {
        None  = 0
        Adam7 = 1
    }

    #[Swag.EnumFlags]
    enum DecodeColorType: u8
    {
        Grayscale = 0
        Paletted  = 1
        Color     = 2
        Alpha     = 4
    }

    struct Header
    {
        width:             u32
        height:            u32
        bitDepth:          u8
        colorType:         DecodeColorType
        compressionMethod: u8
        filterMethod:      u8
        interlaceMethod:   InterlaceMethod
    }

    // The validated nonempty IDAT/fdAT chunks for an indexed frame. Other
    // ancillary chunks may lie between the first and last payload.
    //
    // A position is the one of the header of a chunk, so it is never 0: an IHDR chunk comes before them.
    struct FramePayload
    {
        first: u64     // Position of the first chunk, 0 when there is none.
        last:  u64     // Position of the last chunk.
        size:  u64     // Number of bytes of all payloads.
    }

    // Progress through the animation chunks, whose order the format fixes.
    struct AnimationState
    {
        declaredFrames: u32
        sequence:       u64
        frameHasData:   bool
        currentFrame:   s32 = -1
    }
}

// Decodes PNG images, including palettes, transparency, filters, and Adam7 passes.
//
// The decoder is opaque and reports malformed chunks or unsupported data through `fail`.
#[Opaque]
internal struct Decoder
{
    // Decoding state of one image: the chunk cursor, the palette and transparency chunks it
    // collected, and the scanline buffers it defilters into. Decode through the module entry
    // points; nothing here survives the call.

    private
    {
        decOptions: DecodeOptions     // Options the caller asked for.
        #[Swag.View]
        input:            maybe [..] const u8     // Bytes of the file, which the caller owns.
        cursor:           u64            // Position of the next byte to read.
        isPastEnd:        bool           // Whether a read went past the end of the file.
        chunkStart:       u64            // Position of the header of the last chunk read.
        header:           Header         // Image header of the stream.
        inChannels:       s32            // Channels present in the source.
        outChannels:      s32            // Channels written to the destination.
        dcmpBuf:          Array!{u8}     // Decompressed scanlines before defiltering.
        transparency:     [256] u8       // Alphas or color key of the transparency chunk.
        transparentCount: u64            // Number of valid bytes of 'transparency'.
        palette:          [256] u32      // Palette entries of an indexed stream.
        paletteCount:     s32            // Number of valid palette entries.
        seenTRSN:         bool           // Whether a transparency chunk was seen.
        seenBKGD:         bool           // Whether a background chunk was seen.
        seenPLTE:         bool           // Whether a palette chunk was seen.
        appleOptimized:   bool           // CgBI uses raw Deflate and BGR(A) byte order.
        animation:        ImageSetInfo
        defaultData:      FramePayload
        frameData:        Array!{FramePayload}
        metadata:         Array!{ImageMetadata}
        validatedThrough: s32 = -1
    }
}

private impl FramePayload
{
    // Adds the chunk at `start`, which holds `size` bytes of the picture.
    mtd add(start, size: u64)
    {
        if not size
        {
            return
        }

        if not .first
        {
            .first = start
        }

        .last = start
        .size += size
    }

    // Returns the bytes of the picture, joined in `joined` when several chunks hold them.
    mtd assemble(input: [..] const u8, joined: *Array!{u8})->[..] const u8
        where ends joined.buffer
        where result from input
        where result from joined
    {
        if .first == .last
        {
            return .first ? chunkBytes(input, .first) : []
        }

        joined.grow(.size)
        var at = .first
        while at <= .last
        {
            joined.add(chunkBytes(input, at))
            at += cast(u64, Math.readBigEndian!{u32}(input, at)) + 12
        }

        Swag.assert(joined.count == .size)
        return joined.toSlice()
    }

    // Returns the picture bytes of the validated chunk at `start`, and nothing for a chunk of another type.
    func chunkBytes(input: [..] const u8, start: u64)->[..] const u8
    {
        let payload = input[start + 8 until start + 8 + Math.readBigEndian!{u32}(input, start)]
        switch Swag.byteSwap(Math.readBigEndian!{u32}(input, start + 4))
        {
        case ChunkType.IDAT: return payload

        // The first four bytes are the sequence number.
        case ChunkType.FDAT: return payload[4 to]
        default: return []
        }
    }
}

impl Decoder
{
    // Tells whether a compressed or international text starts with a keyword and holds more.
    func isTextChunk(payload: [..] const u8)->bool
    {
        let count = Slice.findLinear(payload, 0_u8)
        return count >= 1 and count <= 79 and payload.count > count + 2
    }

    mtd getExpectedDecompressedSize()->u64
    {
        if .header.interlaceMethod == .None
        {
            return (.getStrideIn(.header.width) + 1) * .header.height
        }

        var result: u64
        for pass in 7
        {
            let originX = cast(u64, Adam7OrigX[pass])
            let originY = cast(u64, Adam7OrigY[pass])
            if .header.width <= originX or .header.height <= originY
            {
                continue
            }

            let spacingX = cast(u64, Adam7SpacingX[pass])
            let spacingY = cast(u64, Adam7SpacingY[pass])
            let width    = (.header.width - originX + spacingX - 1) / spacingX
            let height   = (.header.height - originY + spacingY - 1) / spacingY
            result += (.getStrideIn(cast(u32, width)) + 1) * height
        }

        return result
    }

    mtd safeTRNSData()->[..] const u8 => .transparency[until .transparentCount]

    // Returns the bytes of the file.
    mtd bytes()->[..] const u8
        where result from .input
    {
        return unwrap .input
    }

    // Reads a big-endian number. Past the end of the file, it is 0 and 'isPastEnd' becomes true.
    mtd readU32()->u32
    {
        if .bytes().count - .cursor < 4
        {
            .cursor    = .bytes().count
            .isPastEnd = true
            return 0
        }

        let value = Math.readBigEndian!{u32}(.bytes(), .cursor)
        .cursor += 4
        return value
    }

    mtd readChunkHeader()->ChunkHeader
    {
        .chunkStart = .cursor
        let length = .readU32()
        let type   = Swag.byteSwap(.readU32())
        return {length, type}
    }

    // Returns the payload of a chunk whose header was just read.
    mtd readChunk(ch: ChunkHeader)->[..] const u8 fail
        where result from .input
    {
        var isIntact: bool
        let result = try .readChunkUnverified(ch, ref isIntact)
        if not isIntact
        {
            fail InvalidFormatError{"invalid checksum"}
        }

        return result
    }

    // Reads a chunk that the picture can do without, and reports whether its checksum holds.
    mtd readChunkUnverified(ch: ChunkHeader, isIntact: *bool)->[..] const u8 fail
        where result from .input
    {
        if .bytes().count - .cursor < ch.length
        {
            fail InvalidFormatError{"invalid chunk"}
        }

        let payload = .bytes()[.cursor until .cursor + ch.length]
        .cursor += ch.length

        // The checksum covers the four bytes of the type, as they were read, then the payload.
        var crc: Hash.Crc32
        crc.update(.bytes()[.chunkStart + 4 until .chunkStart + 8])
        crc.update(payload)

        let expected = .readU32()
        if .isPastEnd
        {
            fail InvalidFormatError{"PNG data ends before the chunk checksum"}
        }

        deref isIntact = expected == crc.value()
        return payload
    }

    mtd readHeader(ch: ChunkHeader) fail
    {
        if ch.length != 13
        {
            fail InvalidFormatError{"PNG IHDR chunk size is not 13 bytes"}
        }

        let chunk = try .readChunk(ch)
        .header = {
            width: Math.readBigEndian!{u32}(chunk, 0),
            height: Math.readBigEndian!{u32}(chunk, 4),
            bitDepth: chunk[8],
            colorType: cast(DecodeColorType, chunk[9]),
            compressionMethod: chunk[10],
            filterMethod: chunk[11],
            interlaceMethod: chunk[12] == 1 ? InterlaceMethod.Adam7 : .None}
        let colorType = cast(u8, .header.colorType)
        if .appleOptimized and
           (.header.bitDepth != 8 or
            (colorType != 2 and colorType != 6) or
            .header.interlaceMethod != .None)
        {
            fail UnsupportedFormatError{"CgBI requires noninterlaced 8-bit true color"}
        }

        with me.header
        {
            if .width == 0 or .height == 0
            {
                fail InvalidFormatError{"invalid dimensions"}
            }

            if cast(u64, .width) * .height > 0x1FFFFFFF
            {
                fail UnsupportedFormatError{"PNG image needs more than 2 GiB of decoded pixel memory"}
            }

            if .compressionMethod != 0
            {
                fail InvalidFormatError{"invalid compression mtd"}
            }

            if .filterMethod != 0
            {
                fail InvalidFormatError{"invalid filter mtd"}
            }

            if chunk[12] > 1
            {
                fail InvalidFormatError{"invalid interlace mtd"}
            }

            switch cast(u8, .colorType)
            {
            case 0:
                if .bitDepth != 1 and
                   .bitDepth != 2 and
                   .bitDepth != 4 and
                   .bitDepth != 8 and
                   .bitDepth != 16
                {
                    fail UnsupportedFormatError{"unsupported bit depth"}
                }

            case 2:
                if .bitDepth != 8 and .bitDepth != 16
                {
                    fail UnsupportedFormatError{"unsupported bit depth"}
                }

            case 3:
                if .bitDepth != 1 and .bitDepth != 2 and .bitDepth != 4 and .bitDepth != 8
                {
                    fail UnsupportedFormatError{"unsupported bit depth"}
                }

            case 4, 6:
                if .bitDepth != 8 and .bitDepth != 16
                {
                    fail UnsupportedFormatError{"unsupported bit depth"}
                }

            default:
                fail InvalidFormatError{"invalid color type"}
            }

            if me.header.colorType & .Paletted
            {
                me.inChannels = 1
            }
            else if me.header.colorType & .Color
            {
                me.inChannels = 3
            }
            else
            {
                me.inChannels = 1
            }

            if me.header.colorType & .Alpha
            {
                me.inChannels += 1
            }

            let inputBytesPerPixel = cast(u64, me.inChannels) * (.bitDepth == 16 ? 2 : 1)
            if cast(u64, .width) * .height * inputBytesPerPixel > 0x7FFFFFFF
            {
                fail UnsupportedFormatError{"PNG image needs more than 2 GiB of decoded pixel memory"}
            }
        }
    }

    // Keeps the default picture of a file whose animation chunks contradict each other.
    mtd dropAnimation()
        where ends .animation.frames
        where ends .frameData
    {
        .animation.frames.clear()
        .frameData.clear()
        .animation.loopCount = 1
        .animation.isAnimationDropped = true
    }

    // Reads one animation chunk. Returns false when the file cannot be animated because of it.
    //
    // Every sequence number must follow the previous one, so a missing or moved chunk is noticed.
    mtd readAnimationChunk(ch: ChunkHeader, state: *AnimationState, seenIDAT: bool)->bool fail
        where ends .animation.frames
    {
        var isIntact: bool
        let data = try .readChunkUnverified(ch, ref isIntact)
        if not isIntact
        {
            return false
        }

        if ch.type == ChunkType.ACTL
        {
            if state.declaredFrames or seenIDAT or ch.length != 8
            {
                return false
            }

            state.declaredFrames = Math.readBigEndian!{u32}(data, 0)
            .animation.loopCount = Math.readBigEndian!{u32}(data, 4)
            return state.declaredFrames != 0
        }

        if ch.length < 4 or Math.readBigEndian!{u32}(data, 0) != state.sequence
        {
            return false
        }

        state.sequence += 1
        if ch.type == ChunkType.FDAT
        {
            if not seenIDAT or state.currentFrame < 0
            {
                return false
            }

            state.frameHasData = true
            return true
        }

        if ch.length != 26 or
           cast(u64, state.declaredFrames) <= .animation.frames.count or
           (state.currentFrame >= 0 and not state.frameHasData)
        {
            return false
        }

        state.currentFrame += 1
        state.frameHasData = false
        try .decOptions.checkFrameCount(.animation.frames.count + 1)

        let width       = Math.readBigEndian!{u32}(data, 4)
        let height      = Math.readBigEndian!{u32}(data, 8)
        let x           = Math.readBigEndian!{u32}(data, 12)
        let y           = Math.readBigEndian!{u32}(data, 16)
        let numerator   = (cast(u16, data[20]) << 8) | data[21]
        let denominator = (cast(u16, data[22]) << 8) | data[23]
        if not width or
           not height or
           width > .header.width or
           height > .header.height or
           x > .header.width - width or
           y > .header.height - height or
           data[24] > 2 or
           data[25] > 1
        {
            return false
        }

        // The default picture is the first frame, so both cover the canvas.
        if not seenIDAT and (x or y or width != .header.width or height != .header.height)
        {
            return false
        }

        var disposal: ImageDisposal
        if data[24] == 2
        {
            disposal = state.currentFrame == 0 ? .Background : .Previous
        }
        else
        {
            disposal = data[24] == 1 ? .Background : .Keep
        }

        .animation.frames.add(ImageFrameInfo{
            kind: .Animation,
            width: cast(s32, width),
            height: cast(s32, height),
            x: cast(s32, x),
            y: cast(s32, y),
            durationSeconds: cast(f64, numerator) / (denominator ? denominator : 100),
            disposal: disposal,
            blend: data[25] ? ImageBlend.Over : .Replace})
        return true
    }

    mtd doIt!{INDEX_FRAMES: bool, Signature: bool = true}(buffer: [..] const u8, selected: s32 = -1, previewFactor: u32 = 1, previewReady: maybe *bool = null)->Image fail
        where ends .animation.frames
        where ends .dcmpBuf
        where ends .frameData
        where .input keeps buffer
        where waits
    {
        .input     = buffer
        .cursor    = 0
        .isPastEnd = false

        #static if Signature
        {
            if buffer.count < 8 or Math.readLittleEndian!{u64}(buffer, 0) != 0x0A1A0A0D474E5089
            {
                fail InvalidFormatError{"not a png"}
            }

            .cursor = 8
        }

        var result:    #returntype
        var frameData: Array!{u8}
        var idat:      FramePayload
        #static if INDEX_FRAMES
        {
            var idatSpan: FramePayload
        }

        // Zero-initialized: on iterations where 'chIsHere' skips the peek, the header
        // was already loaded by the look-ahead; the flow analysis cannot prove it.
        var ch: ChunkHeader

        var firstChunk = true
        var seenIEND   = false
        var seenIDAT   = false
        var chIsHere   = false
        var state: AnimationState

        while not seenIEND
        {
            // Peek a chunk header only if it's not already done
            if not chIsHere
            {
                ch = .readChunkHeader()
            }

            chIsHere = false
            if .isPastEnd
            {
                fail InvalidFormatError{"invalid chunk"}
            }

            if ch.type == ChunkType.CGBI
            {
                if not Signature or not firstChunk or .appleOptimized
                {
                    fail InvalidFormatError{"PNG CgBI chunk is duplicate or misplaced"}
                }

                discard try .readChunk(ch)
                .appleOptimized = true
                continue
            }

            if firstChunk and ch.type != ChunkType.IHDR
            {
                fail InvalidFormatError{"PNG data does not start with an IHDR chunk"}
            }

            switch ch.type
            {
            case ChunkType.IHDR:
                if not firstChunk
                {
                    fail InvalidFormatError{"PNG data contains more than one IHDR chunk"}
                }

                try .readHeader(ch)
                .animation.canvasWidth  = cast(s32, .header.width)
                .animation.canvasHeight = cast(s32, .header.height)

            case ChunkType.ACTL, ChunkType.FCTL, ChunkType.FDAT:
                if .appleOptimized
                {
                    fail UnsupportedFormatError{"CgBI animation is unsupported"}
                }

                if .animation.isAnimationDropped
                {
                    var isIntact: bool
                    discard try .readChunkUnverified(ch, ref isIntact)
                }
                else if not try .readAnimationChunk(ch, ref state, seenIDAT)
                {
                    .dropAnimation()
                }
                else if ch.type == ChunkType.FCTL
                {
                    #static if INDEX_FRAMES
                    {
                        .frameData.add({})
                    }
                }
                else if ch.type == ChunkType.FDAT
                {
                    // The first four bytes are the sequence number.
                    #static if INDEX_FRAMES
                    {
                        .frameData.backPtr().add(.chunkStart, ch.length - 4)
                    }
                    else
                    {
                        if .decOptions.decodePixels and selected == state.currentFrame
                        {
                            frameData.add(.bytes()[.chunkStart + 12 until .chunkStart + 8 + ch.length])
                        }
                    }
                }

            case ChunkType.TRNS:
                if .appleOptimized
                {
                    fail UnsupportedFormatError{"CgBI color-key transparency is unsupported"}
                }

                if .seenTRSN
                {
                    fail InvalidFormatError{"PNG data contains more than one tRNS chunk"}
                }

                if seenIDAT
                {
                    fail InvalidFormatError{"PNG tRNS chunk appears after image data"}
                }

                if .header.colorType & .Paletted and not .seenPLTE
                {
                    fail InvalidFormatError{"PNG indexed-color tRNS chunk appears before PLTE"}
                }

                if .header.colorType & .Alpha
                {
                    fail InvalidFormatError{"PNG image with alpha contains a tRNS chunk"}
                }

                .seenTRSN    = true
                .outChannels += 1     // transparency mask, add an alpha channel
                let alphas = try .readChunk(ch)
                let transparencySize = alphas.count
                if cast(u8, .header.colorType) == 0 and transparencySize != 2
                {
                    fail InvalidFormatError{"PNG grayscale tRNS chunk size is not 2 bytes"}
                }

                if cast(u8, .header.colorType) == 2 and transparencySize != 6
                {
                    fail InvalidFormatError{"PNG true-color tRNS chunk size is not 6 bytes"}
                }

                if .header.colorType & .Paletted and (transparencySize == 0 or transparencySize > cast(u64, .paletteCount))
                {
                    fail InvalidFormatError{"PNG indexed-color tRNS chunk exceeds the palette"}
                }

                // An indexed file has at most 256 alphas, and the others 6 bytes at most.
                Slice.copy(.transparency[until transparencySize], alphas)
                .transparentCount = transparencySize

            case ChunkType.BKGD:
                if .seenBKGD
                {
                    fail InvalidFormatError{"PNG data contains more than one bKGD chunk"}
                }

                if seenIDAT
                {
                    fail InvalidFormatError{"PNG bKGD chunk appears after image data"}
                }

                if .header.colorType & .Paletted and not .seenPLTE
                {
                    fail InvalidFormatError{"PNG indexed-color bKGD chunk appears before PLTE"}
                }

                let data = try .readChunk(ch)
                switch cast(u8, .header.colorType)
                {
                case 0, 4:
                    if data.count != 2
                    {
                        fail InvalidFormatError{"PNG grayscale bKGD chunk size is not 2 bytes"}
                    }

                    if .header.bitDepth < 16
                    {
                        let maxSample = (1_u32 << cast(u32, .header.bitDepth)) - 1
                        if cast(u32, Math.readBigEndian!{u16}(data, 0)) > maxSample
                        {
                            fail InvalidFormatError{"PNG grayscale bKGD sample exceeds the bit depth"}
                        }
                    }

                case 2, 6:
                    if data.count != 6
                    {
                        fail InvalidFormatError{"PNG true-color bKGD chunk size is not 6 bytes"}
                    }

                    if .header.bitDepth < 16
                    {
                        let maxSample = (1_u32 << cast(u32, .header.bitDepth)) - 1
                        for component in 3
                        {
                            if cast(u32, Math.readBigEndian!{u16}(data, component * 2)) > maxSample
                            {
                                fail InvalidFormatError{"PNG true-color bKGD sample exceeds the bit depth"}
                            }
                        }
                    }

                case 3:
                    if data.count != 1
                    {
                        fail InvalidFormatError{"PNG indexed-color bKGD chunk size is not 1 byte"}
                    }

                    if data[0] >= .paletteCount
                    {
                        fail InvalidFormatError{"PNG bKGD palette index exceeds the palette"}
                    }
                }

                .seenBKGD = true

            case ChunkType.IEND:
                if ch.length
                {
                    fail InvalidFormatError{"PNG IEND chunk is not empty"}
                }

                seenIEND = true
                discard try .readChunk(ch)

            case ChunkType.IDAT:
                if seenIDAT
                {
                    fail InvalidFormatError{"invalid IDAT chunk"}
                }

                while ch.type == ChunkType.IDAT
                {
                    discard try .readChunk(ch)
                    #static if INDEX_FRAMES
                    {
                        idatSpan.add(.chunkStart, ch.length)
                    }

                    if .decOptions.decodePixels and
                       (selected < 0 or selected == state.currentFrame) and
                       ch.length
                    {
                        idat.add(.chunkStart, ch.length)
                    }

                    if state.currentFrame >= 0
                    {
                        state.frameHasData = true
                    }

                    ch = .readChunkHeader()
                    if .isPastEnd
                    {
                        fail InvalidFormatError{"invalid chunk"}
                    }
                }

                #static if INDEX_FRAMES
                {
                    .defaultData = idatSpan
                    if not .frameData.isEmpty()
                    {
                        deref .frameData.backPtr() = idatSpan
                    }
                }

                chIsHere, seenIDAT = true

            case ChunkType.PLTE:
                if .seenPLTE
                {
                    fail InvalidFormatError{"PNG data contains more than one PLTE chunk"}
                }

                if seenIDAT
                {
                    fail InvalidFormatError{"PNG PLTE chunk appears after image data"}
                }

                if .seenTRSN
                {
                    fail InvalidFormatError{"PNG PLTE chunk appears after tRNS"}
                }

                if .seenBKGD
                {
                    fail InvalidFormatError{"PNG PLTE chunk appears after bKGD"}
                }

                if cast(u8, .header.colorType) == 0 or cast(u8, .header.colorType) == 4
                {
                    fail InvalidFormatError{"PNG grayscale image contains a PLTE chunk"}
                }

                let chunk = try .readChunk(ch)
                let len   = chunk.count
                if len == 0 or len % 3 != 0 or len > 768
                {
                    fail InvalidFormatError{"PNG PLTE chunk has no complete palette entries"}
                }

                if .header.colorType & .Paletted and len / 3 > 1 << .header.bitDepth
                {
                    fail InvalidFormatError{"PNG palette has more entries than its bit depth can address"}
                }

                .seenPLTE = true
                for var i = 0_u64; i < len; i += 3
                {
                    let col = (cast(u32, chunk[i]) << 16) |
                              (cast(u32, chunk[i + 1]) << 8) |
                              chunk[i + 2]
                    .palette[i / 3] = col
                }

                .paletteCount = cast(u32, (len / 3))

            case ChunkType.TEXt:
                let chunk = try .readChunk(ch)
                if .decOptions.decodeMetadata
                {
                    let len = chunk.count
                    if len > 1
                    {
                        var sep = 0_u64
                        while sep < len and chunk[sep] != 0
                        {
                            sep += 1
                        }

                        var md: ImageMetadata
                        md.tag = cast(string, chunk[until sep])
                        if sep + 1 < len
                        {
                            md.value = cast(string, chunk[sep + 1 to])
                        }

                        result.metadata.add(md)
                    }
                }

            // An invalid density or text does not prevent reading the picture.
            case ChunkType.PHYs, ChunkType.ZTXt, ChunkType.ITXt:
                let isDensity = ch.type == ChunkType.PHYs
                let isPacked  = ch.type == ChunkType.ZTXt
                let payload   = try .readChunk(ch)
                if not .decOptions.decodeMetadata or not (isDensity ? payload.count == 9 : isTextChunk(payload))
                {
                    break
                }

                let packet = isDensity or isPacked ? Array!{u8}{} : Metadata.internationalPacket(payload)
                if packet.count
                {
                    result.metadata.add(Metadata.xmpRecord(packet.toSlice()))
                    break
                }

                var record: ImageMetadata
                record.tag = isDensity ? "pHYs" : isPacked ? "zTXt" : "iTXt"
                record.value.add(payload)
                result.metadata.add(#move record)

            case ChunkType.EXIf:
                let chunk = try .readChunk(ch)
                if .decOptions.decodeMetadata
                {
                    var metadata: ImageMetadata
                    metadata.tag       = "Exif"
                    metadata.signature = 1
                    metadata.value     = cast(string, chunk)
                    result.metadata.add(#move metadata)
                }

            default:

                // The first letter of a chunk that the picture needs is a capital.
                if ch.type & 0x20 == 0
                {
                    fail UnsupportedFormatError{"PNG decoder does not support an unknown critical chunk"}
                }

                discard try .readChunk(ch)
            }

            firstChunk = false
        }

        if not seenIDAT
        {
            fail InvalidFormatError{"missing IDAT chunk"}
        }

        if .header.colorType & .Paletted and not .seenPLTE
        {
            fail InvalidFormatError{"missing PLTE chunk"}
        }

        let isAnimated = state.declaredFrames != 0 and not .animation.isAnimationDropped
        if isAnimated and (.animation.frames.count != state.declaredFrames or not state.frameHasData)
        {
            .dropAnimation()
        }

        if selected >= 0
        {
            if cast(u64, selected) >= .animation.frames.count
            {
                fail InvalidFormatError{"PNG animation frame index is out of range"}
            }

            .header.width  = cast(u32, .animation.frames[selected].width)
            .header.height = cast(u32, .animation.frames[selected].height)
        }

        // Initialize image at the source precision whenever Pixel has a matching storage format. init() resets
        // the whole Image payload, so keep metadata parsed from pre-IDAT chunks.
        var metadata  = #move result.metadata
        let colorType = cast(u8, .header.colorType)
        let is16Bit   = .header.bitDepth == 16
        var outputFormat: PixelFormat
        switch colorType
        {
        case 0:
            if is16Bit
            {
                outputFormat = .seenTRSN ? .GrayAlpha16 : .Gray16
            }
            else
            {
                outputFormat = .seenTRSN ? .GrayAlpha8 : .Gray8
            }

        case 2:
            if is16Bit
            {
                outputFormat = .seenTRSN ? .RGBA16 : .RGB16
            }
            else
            {
                outputFormat = .seenTRSN ? .RGBA8 : .RGB8
            }

        case 3:
            outputFormat = .seenTRSN ? .RGBA8 : .RGB8

        case 4:
            outputFormat = is16Bit ? .GrayAlpha16 : .GrayAlpha8

        case 6:
            outputFormat = is16Bit ? .RGBA16 : .RGBA8
        }

        if .appleOptimized
        {
            outputFormat = colorType == 6 ? .BGRA8 : .BGR8
        }

        .outChannels = outputFormat.channels()
        let sourceWidth   = cast(s32, .header.width)
        let sourceHeight  = cast(s32, .header.height)
        let outputBytes   = cast(u64, sourceWidth) * cast(u64, sourceHeight) * cast(u64, outputFormat.bitsPerPixel() / 8)
        let previewWidth  = (cast(u64, sourceWidth) - 1) / previewFactor + 1
        let previewHeight = (cast(u64, sourceHeight) - 1) / previewFactor + 1
        let previewBytes  = previewWidth * previewHeight * cast(u64, outputFormat.bitsPerPixel() / 8)
        let rowBytes      = cast(u64, sourceWidth) * cast(u64, .inChannels)
        let nativePreview = previewReady and
                            previewFactor > 1 and
                            .animation.frames.isEmpty() and
                            .header.interlaceMethod == .None and
                            .header.bitDepth == 8 and
                            not .seenTRSN and
                            .inChannels == .outChannels and
                            (.header.colorType == .Grayscale or
                             .header.colorType == .Color or
                             .header.colorType == .Alpha or
                             .header.colorType == (.Color | .Alpha)) and
                            rowBytes + previewBytes < outputBytes
        if previewReady
        {
            deref previewReady = nativePreview
        }

        if previewFactor > 1 and not nativePreview
        {
            try .decOptions.checkImage(sourceWidth, sourceHeight, outputFormat)
            result.init(sourceWidth, sourceHeight, outputFormat, .decodedAlphaMode(outputFormat))
            result.metadata = #move metadata
            return result
        }

        if nativePreview
        {
            try .decOptions.checkImage(sourceWidth, sourceHeight, outputFormat)
        }

        let imageWidth  = nativePreview ? cast(s32, (cast(u64, sourceWidth) - 1) / previewFactor + 1) : sourceWidth
        let imageHeight = nativePreview ? cast(s32, (cast(u64, sourceHeight) - 1) / previewFactor + 1) : sourceHeight
        try .decOptions.checkImage(imageWidth, imageHeight, outputFormat)
        let decodedBytes = cast(u64, .header.width) * .header.height * cast(u64, outputFormat.bitsPerPixel() / 8)
        if decodedBytes > 0x7FFFFFFF
        {
            fail UnsupportedFormatError{"PNG image needs more than 2 GiB of decoded pixel memory"}
        }

        result.init(imageWidth, imageHeight, outputFormat, .decodedAlphaMode(outputFormat))
        result.metadata = #move metadata
        for ref frame in .animation.frames
        {
            frame.pixelFormat = outputFormat
        }

        // We are done if user does not want pixels
        if not .decOptions.decodePixels
        {
            return result
        }

        // Validate all chunks before assembling the stream. A single payload needs no copy.
        let scale = nativePreview ? previewFactor : 1
        if frameData.isEmpty()
        {
            var joined: Array!{u8}
            try .renderPixels(ref result, idat.assemble(buffer, ref joined), scale)
            return result
        }

        // The first frame can go on in chunks of its own after the ones of the default picture.
        var joined: Array!{u8}
        var whole:  Array!{u8}
        whole.reserve(idat.size + frameData.count)
        whole.add(idat.assemble(buffer, ref joined))
        whole.add(frameData.toSlice())
        try .renderPixels(ref result, whole.toSlice(), scale)
        return result
    }

    // A previously validated replacement for the canvas can begin replay.
    // Keep the preceding pixels for any frame that needs Previous disposal.
    mtd replayFrame(target, next: s32)->s32
    {
        var index = Math.min(target, .validatedThrough)
        while index > next
        {
            let frame = ref .animation.frames[index]
            if frame.disposal != .Previous and
               frame.blend == .Replace and
               frame.x == 0 and
               frame.y == 0 and
               frame.width == .animation.canvasWidth and
               frame.height == .animation.canvasHeight
            {
                return index
            }

            index -= 1
        }

        return next
    }

    mtd decodedAlphaMode(format: PixelFormat)->AlphaMode
    {
        return .appleOptimized and format == .BGRA8 ? .Premultiplied : .Straight
    }

    mtd inflateScanlines(compressed: [..] const u8, decodedSize: u64) fail
        where ends .dcmpBuf
    {
        if .appleOptimized
        {
            // Apple omits the zlib framing. The PNG chunk CRCs have already been checked,
            // and the raw stream may emit only the declared scanline bytes.
            var inflater: Compress.Inflate
            .dcmpBuf.resize(0)
            .dcmpBuf.reserve(decodedSize)
            try inflater.decompress(ref .dcmpBuf, compressed, maxOutputSize: decodedSize)
        }
        else
        {
            var zlib: Compress.ZLib
            .dcmpBuf = try zlib.decompress(compressed, decodedSize)
        }

        if .dcmpBuf.count != decodedSize
        {
            fail InvalidFormatError{"invalid PNG decompressed scanline size"}
        }
    }

    mtd renderPixels(result: *Image, compressed: [..] const u8, previewFactor: u32 = 1) fail
        where ends .dcmpBuf
        where lends result
        where ends result.pixels
        where waits
    {
        if previewFactor > 1
        {
            try .renderPreviewRows(result, compressed, previewFactor)
            return
        }

        let is16Bit = .header.bitDepth == 16

        // Native-depth rows can be defiltered in the final pixel buffer. For 16-bit samples,
        // swap byte order once the filters no longer need the encoded byte order.
        let bytesPerSample = .header.bitDepth == 16 ? 2_u64 : 1_u64
        let samplesSize    = cast(u64, .header.width) * cast(u64, .header.height) * cast(u64, .inChannels) * bytesPerSample
        let nativeDepth    = .header.bitDepth >= 8
        let intoResult     = nativeDepth and .inChannels == .outChannels
        let expandInResult = nativeDepth and
                             .seenTRSN and
                             (.header.colorType == .Grayscale or .header.colorType == .Color)
        let isPalette = .header.colorType & .Paletted
        let gpuPalette = isPalette and .decOptions.palettePlacement == .Gpu
        let hasKey = .seenTRSN and .inChannels != .outChannels and
                     (.header.colorType == .Grayscale or .header.colorType == .Color)
        let packedDepth = .header.bitDepth < 8 and .header.interlaceMethod == .None ? .header.bitDepth : 0_u8
        let gpuSamples = not isPalette and (is16Bit or hasKey or packedDepth) and .decOptions.samplePlacement == .Gpu
        let oneBitPalette = not gpuPalette and .header.bitDepth == 1 and
                            .header.colorType & .Paletted and
                            .header.interlaceMethod == .None and
                            .paletteCount == 2 and
                            samplesSize >= 64 * 1024
        try .inflateScanlines(compressed, .getExpectedDecompressedSize())
        let packedSize = packedDepth ? .getStrideIn(.header.width) * .header.height : 0_u64
        if gpuPalette and packedDepth
        {
            try .renderPackedPaletteOnHardware(result, packedSize)
            return
        }

        if gpuSamples
        {
            try .renderSamplesOnHardware(result, packedDepth ? packedSize : samplesSize, hasKey, packedDepth)
            return
        }

        result.allocPixels()
        if oneBitPalette
        {
            if not .convertOneBitPalette(result)
            {
                fail InvalidFormatError{"invalid PNG row filter"}
            }

            return
        }

        if intoResult
        {
            let pixels = result.pixels.toSlice()[until samplesSize]
            if not .defilterImage(pixels)
            {
                fail InvalidFormatError{"invalid PNG row filter"}
            }

            if is16Bit
            {
                convert16Samples(pixels, pixels)
            }

            return
        }

        if expandInResult
        {
            // For a color key, reconstruct samples at the end of the final buffer. Forward
            // expansion adds one sample per pixel without reaching any unread source samples.
            let pixels = result.pixels.toSlice()[result.byteCount - samplesSize until result.byteCount]
            if not .defilterImage(pixels)
            {
                fail InvalidFormatError{"invalid PNG row filter"}
            }

            if is16Bit
            {
                .convert16(result, pixels)
            }
            else
            {
                .convert8(result, pixels)
            }

            return
        }

        var samples: Array!{u8}
        samples.resize(samplesSize)
        if not .defilterImage(samples.toSlice())
        {
            fail InvalidFormatError{"invalid PNG row filter"}
        }

        // A complete palette covers every index representable by the source samples.
        if .header.colorType & .Paletted and
           .paletteCount < (1 << .header.bitDepth) and
           hasInvalidPaletteIndex(samples.toSlice(), cast(u8, .paletteCount))
        {
            fail InvalidFormatError{"PNG pixel index exceeds the palette"}
        }

        if gpuPalette
        {
            try .expandPaletteOnHardware(result, samples.toSlice())
            return
        }

        .convert8(result, samples.toSlice())
    }

    mtd renderPreviewRows(result: *Image, compressed: [..] const u8, factor: u32) fail
        where ends .dcmpBuf
        where ends result.pixels
    {
        let rowBytes    = cast(u64, .header.width) * cast(u64, .inChannels)
        let decodedSize = .getExpectedDecompressedSize()
        if .decOptions.maxDecodedBytes and decodedSize > .decOptions.maxDecodedBytes
        {
            fail UnsupportedFormatError{"PNG preview scanlines exceed the decoded byte limit"}
        }

        try .inflateScanlines(compressed, decodedSize)

        var current: Array!{u8}
        current.resize(rowBytes)
        result.allocPixels()

        let targetHeight = cast(u64, result.height)
        let targetStride = cast(u64, result.width) * cast(u64, .inChannels)
        let target       = result.pixels.toSlice()
        let input        = .dcmpBuf.toSlice()
        let channels     = cast(u64, .inChannels)
        var prior: Array!{u8}
        prior.resize(rowBytes)
        var nextOutputY = 0_u64
        for sourceY in cast(u64, .header.height)
        {
            let start  = sourceY * (rowBytes + 1)
            let source = current.toSlice()
            if not .defilterRows(input[start until start + rowBytes + 1], source, {0, cast(s64, rowBytes)}, 1, rowBytes, prior.toSlice())
            {
                fail InvalidFormatError{"invalid PNG row filter"}
            }

            let sampleY = nextOutputY * factor + factor / 2
            if nextOutputY < targetHeight and sourceY == Math.min(sampleY, .header.height - 1)
            {
                let targetY   = targetHeight - nextOutputY - 1
                let outputRow = target[targetY * targetStride until (targetY + 1) * targetStride]
                for x in cast(u64, result.width)
                {
                    let sampleX = Math.min(x * factor + factor / 2, cast(u64, .header.width - 1)) * channels
                    Slice.copy(outputRow[x * channels until (x + 1) * channels], source[sampleX until sampleX + channels])
                }

                nextOutputY += 1
            }

            Slice.copy(prior.toSlice(), source)
        }
    }
}

// JNG supplies trusted geometry and bit depth separately from its noninterlaced PNG alpha payload.
internal func decodeGrayscalePayload(compressed: [..] const u8, width, height: s32, bitDepth: u8)->Image fail
    where waits
{
    var decoder: Decoder
    decoder.header.width    = cast(u32, width)
    decoder.header.height   = cast(u32, height)
    decoder.header.bitDepth = bitDepth
    decoder.inChannels      = 1
    decoder.outChannels     = 1
    var image: Image
    image.init(width, height, bitDepth == 16 ? .Gray16 : .Gray8)
    try decoder.renderPixels(ref image, compressed)
    return #move image
}

// MNG embeds a PNG datastream without a PNG signature.
internal func decodeDatastream(buffer: [..] const u8, options: DecodeOptions)->Image fail
    where waits
{
    var decoder: Decoder
    decoder.decOptions = options
    return try decoder.doIt!{false, false}(buffer)
}

// Decodes PNG bytes using the supplied input and decoded image limits.
//
// Apple CgBI images retain BGR bytes or premultiplied BGRA bytes.
// Malformed or unsupported input fails. The returned image owns its pixel data.
public func decode(bytes: [..] const u8, options: DecodeOptions = {})->Image fail =>
    try Image.decodeWith!{Decoder}(bytes, options)

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => {"PNG - Portable Network Graphics", ".png;.apng"}

    mtd impl decode(buffer: [..] const u8, options: DecodeOptions)->Image fail
    {
        // A local decoder: nothing of the file stays in this one.
        var decoder: Decoder
        decoder.decOptions = options
        return try decoder.doIt!{false}(buffer)
    }
}

internal impl IImagePreviewDecoder for Decoder
{
    mtd impl decodePreview(target: *Image, buffer: [..] const u8, index: u32, sourceWidth, sourceHeight, maximumSide: s32, options: DecodeOptions)->bool fail
        where ends target
    {
        if index or maximumSide <= 0
        {
            return false
        }

        let sourceSide  = Math.max(sourceWidth, sourceHeight)
        let quarterSide = (sourceSide - 1) / 4 + 1
        if quarterSide < maximumSide
        {
            return false
        }

        let eighthSide = (sourceSide - 1) / 8 + 1
        let factor     = eighthSide >= maximumSide ? 8_u32 : 4_u32
        var decoder: Decoder
        decoder.decOptions = options
        var available: bool
        let image = #move try decoder.doIt!{false}(buffer, previewFactor: factor, previewReady: ref available)
        if not available
        {
            return false
        }

        deref target = #move image
        return true
    }
}

impl IImageSetDecoder for Decoder
{
    mtd impl open(buffer: [..] const u8, options: DecodeOptions)->ImageSetInfo fail
        where ends me
        where me keeps buffer
    {
        var indexed: Decoder
        indexed.decOptions = options
        indexed.decOptions.decodePixels = false
        var probe = try indexed.doIt!{true}(buffer)
        indexed.metadata = #move probe.metadata
        if not indexed.animation.frames.count
        {
            indexed.animation.frames.add({width: probe.width, height: probe.height, pixelFormat: probe.pixelFormat})
        }

        deref me = #move indexed
        return .animation
    }

    mtd impl readFrame(index: u32, options: DecodeOptions)->Image fail
    {
        if index >= .animation.frames.count
        {
            fail InvalidFormatError{"PNG image index is out of range"}
        }

        let frame = ref .animation.frames[index]
        var decoder: Decoder
        decoder.decOptions = options
        if options.decodeMetadata and not .decOptions.decodeMetadata
        {
            return try decoder.doIt!{false}(.bytes(), frame.kind == .Animation ? cast(s32, index) : -1)
        }

        // ImageReader owns the bytes that open() validated. Use a fresh output
        // decoder so the indexed header, palette, and frame spans stay intact.
        decoder.header           = .header
        decoder.header.width     = cast(u32, frame.width)
        decoder.header.height    = cast(u32, frame.height)
        decoder.inChannels       = .inChannels
        decoder.outChannels      = .outChannels
        decoder.seenPLTE         = .seenPLTE
        decoder.seenTRSN         = .seenTRSN
        decoder.transparency     = .transparency
        decoder.transparentCount = .transparentCount
        decoder.palette          = .palette
        decoder.paletteCount     = .paletteCount
        decoder.appleOptimized   = .appleOptimized

        try options.checkFrameCount(.animation.frames.count)
        try options.checkImage(frame.width, frame.height, frame.pixelFormat)
        var result: #returntype
        result.init(frame.width, frame.height, frame.pixelFormat, decoder.decodedAlphaMode(frame.pixelFormat))
        if options.decodeMetadata
        {
            result.metadata = .metadata
        }

        if options.decodePixels
        {
            var joined: Array!{u8}
            let span = frame.kind == .Animation ? ref .frameData[index] : ref .defaultData
            try decoder.renderPixels(ref result, span.assemble(.bytes(), ref joined))
            if frame.kind == .Animation and cast(s32, index) == .validatedThrough + 1
            {
                .validatedThrough += 1
            }
        }

        return result
    }
}
