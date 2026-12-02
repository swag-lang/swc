#global public
#global namespace Vp8

using Core, Core.Errors

// Decodes displayed, unscaled VP8 version 0 key pictures to planar 8-bit YUV 4:2:0.
//
// The decoder owns and reuses the storage for one picture. Each packet is self-contained.
#[Swag.Opaque, Swag.NoCopy]
struct Decoder
{
    internal state: Webp.Vp8Decoder
}

impl Decoder
{
    // Reconstructs a complete raw VP8 packet as a borrowed, top-down picture.
    //
    // The expected coded dimensions `width` and `height` are in pixels and must agree
    // with the key picture header. The packet only needs to remain valid during the call.
    // The returned [[Pixel.YuvPlanarView]] is valid until the next decode attempt or until
    // this decoder is released. Rows may be padded to macroblock boundaries.
    // The view uses studio-range BT.601 for display.
    //
    // Inter pictures and unsupported VP8 versions fail with [[Core.Errors.UnsupportedFormatError]].
    // A malformed packet or mismatched dimensions fails with [[Core.Errors.InvalidFormatError]].
    mtd decodeFrame(source: const [..] u8, width, height: s32)->YuvPlanarView fail
    {
        let options = DecodeOptions{}
        if source.count > options.maxInputBytes
        {
            fail UnsupportedFormatError{"VP8 packet exceeds the encoded input limit"}
        }

        let state = &.state
        defer
        {
            state.source         = null
            state.firstPart.data = null
            for index in state.otherPartCount
            {
                state.otherParts[index].data = null
            }
        }

        try Webp.vp8DecodeFrameHeader(state, source)
        if state.header.version or source[7] & 0xC0 or source[9] & 0xC0
        {
            fail UnsupportedFormatError{"VP8 video needs an unscaled version 0 key picture"}
        }

        if state.header.width != width or state.header.height != height
        {
            fail InvalidFormatError{"VP8 picture dimensions differ from the track"}
        }

        try options.checkImage(width, height, .Yuv420)
        try Webp.vp8ParseHeaders(state)
        if state.colorSpace
        {
            fail UnsupportedFormatError{"VP8 picture uses a reserved color space"}
        }

        Webp.vp8AllocatePlanes(state, state.mbHeight)
        state.upMb.fill({})
        for row in state.mbHeight
        {
            Webp.vp8DecodeMacroblockRow(state, row, row)
            if row
            {
                Webp.vp8ApplyFilter(state, row - 1)
            }
        }

        try Webp.vp8CheckPartitions(state)
        Webp.vp8ApplyFilter(state, state.mbHeight - 1)
        return {
            luma: state.y.storage(),
            chromaB: state.cb.storage(),
            chromaR: state.cr.storage(),
            lumaStride: cast(u64, state.yStride),
            chromaStride: cast(u64, state.cStride),
            width,
            height}
    }
}
