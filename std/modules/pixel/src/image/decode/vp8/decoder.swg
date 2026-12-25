#global public
#global namespace Vp8

using Core, Core.Errors

// Decodes VP8 pictures of versions 0 through 3 to planar 8-bit YUV 4:2:0.
//
// Submit the packets in decode order beginning at a key picture. A later key picture
// restarts prediction. The decoder owns the current picture and the codec references.
#[Swag.Opaque, Swag.NoCopy]
struct Decoder
{
    internal
    {
        state:      Webp.Vp8Decoder
        prediction: Prediction
    }
}

impl Decoder
{
    // Reconstructs one complete raw VP8 packet as a borrowed, top-down picture.
    //
    // The expected coded dimensions `width` and `height` are in pixels. They must agree
    // with the key picture header and stay stable within its group. The packet only needs
    // to remain valid during this call.
    //
    // The returned [[Pixel.YuvPlanarView]] is valid until the next decode attempt or until
    // this decoder is released. Rows may be padded to macroblock boundaries. The view uses
    // the default BT.601 studio-range conversion.
    //
    // Reserved VP8 versions, scaled pictures, and undisplayed pictures fail with
    // [[Core.Errors.UnsupportedFormatError]]. Malformed or out-of-sequence packets fail
    // with [[Core.Errors.InvalidFormatError]]. A decode error requires a fresh key picture.
    mtd decodeFrame(source: [..] const u8, width, height: s32)->YuvPlanarView fail
        where ends me
            => try .decodePacket(source, width, height, true)

    // Decodes one VP8 packet in order and updates the decoder's references.
    //
    // The packet may be an undisplayed key or predicted picture. `width` and `height` follow
    // [[Pixel.Vp8.Decoder.decodeFrame]]. A decode error requires a fresh key picture.
    mtd advanceFrame(source: [..] const u8, width, height: s32) fail
        where ends me
    {
        discard try .decodePacket(source, width, height, false)
    }

    #[Swag.Trusted("The state drops its view of the packet before this call returns")]
    private mtd decodePacket(source: [..] const u8, width, height: s32, displayedOnly: bool)->YuvPlanarView fail
        where result from me
        where ends me
    {
        defer #fail .prediction.haveKey = false

        let options = DecodeOptions{}
        if source.count > options.maxInputBytes
        {
            fail UnsupportedFormatError{"VP8 packet exceeds the encoded input limit"}
        }

        if source.count < 3
        {
            fail InvalidFormatError{"VP8 packet ends before the frame tag"}
        }

        let tag     = source[0]
        let version = (tag >> 1) & 7
        let isKey   = (tag & 1) == 0
        if version > 3
        {
            fail UnsupportedFormatError{"VP8 frame uses a reserved version"}
        }

        if displayedOnly and not (tag & 0x10)
        {
            fail UnsupportedFormatError{"VP8 video needs a displayed picture"}
        }

        let state = ref .state
        defer
        {
            state.source         = null
            state.firstPart.data = null
            for index in state.otherPartCount
            {
                state.otherParts[index].data = null
            }
        }

        if isKey
        {
            try Webp.vp8DecodeFrameHeader(state, source, displayedOnly)
            if source[7] & 0xC0 or source[9] & 0xC0
            {
                fail UnsupportedFormatError{"VP8 video needs unscaled pictures"}
            }

            try Webp.vp8ParseHeaders(state)
            if state.colorSpace
            {
                fail UnsupportedFormatError{"VP8 picture uses a reserved color space"}
            }
        }
        else
        {
            if not .prediction.haveKey
            {
                fail InvalidFormatError{"VP8 inter picture needs a preceding key picture"}
            }

            state.header.version       = version
            state.header.firstPartSize = (cast(u32, tag) >> 5) | (cast(u32, source[1]) << 3) | (cast(u32, source[2]) << 11)
            if state.header.firstPartSize > source.count - 3
            {
                fail InvalidFormatError{"VP8 data ends inside the control partition"}
            }

            state.source = source.buffer
            state.size   = cast(u32, source.count)
        }

        if state.header.width != width or state.header.height != height
        {
            fail InvalidFormatError{"VP8 picture dimensions differ from the track"}
        }

        try options.checkImage(width, height, .Yuv420)
        let current = isKey ? 0_u8 : .prediction.freePicture()
        let planes  = ref .prediction.pictures[current]
        state.y  = #move planes.y
        state.cb = #move planes.cb
        state.cr = #move planes.cr
        defer
        {
            planes.y  = #move state.y
            planes.cb = #move state.cb
            planes.cr = #move state.cr
        }

        Webp.vp8AllocatePlanes(state, state.mbHeight)
        if isKey
        {
            try .decodeKeyPicture(state, current)
        }
        else
        {
            try .prediction.decodePicture(state, current)
        }

        return {
            luma: state.y.storage(),
            chromaB: state.cb.storage(),
            chromaR: state.cr.storage(),
            lumaStride: cast(u64, state.yStride),
            chromaStride: cast(u64, state.cStride),
            width,
            height}
    }

    private mtd decodeKeyPicture(state: *Webp.Vp8Decoder, current: u8) fail
    {
        let width  = cast(u64, state.mbWidth)
        let height = cast(u64, state.mbHeight)
        .prediction.segments.resize(width * height)
        state.upMb.fill({})
        for row in state.mbHeight
        {
            let at = cast(u64, row) * width
            Webp.vp8DecodeMacroblockRow!{true}(state, row, row, .prediction.segments.storage() + at)
            try Webp.vp8CheckPartitions(state)
            if row
            {
                Webp.vp8ApplyFilter(state, row - 1)
            }
        }

        Webp.vp8ApplyFilter(state, state.mbHeight - 1)
        if not state.refreshEntropy
        {
            state.tokenProb = Webp.VP8_DEFAULT_TOKEN_PROB
        }

        .prediction.setKey(current)
    }
}
