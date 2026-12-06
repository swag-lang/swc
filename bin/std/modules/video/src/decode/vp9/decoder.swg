//! Format: VP9 Profile 0 intra, show-existing and stationary inter frames.
//! Role: Owns decoded surfaces and refreshes the reference map in coded order.
//
#global namespace Vp9
#global internal

using Core.Errors, Pixel

struct DecodedPicture
{
    info:    ReferencePicture
    surface: const *PlanarFrame?
}

impl DecodedPicture
{
    mtd const frame()->const *PlanarFrame => unwrap .surface
}

struct Decoder
{
    private
    {
        references:   ReferenceSlots
        frames:       [9] PlanarFrame     // Eight references plus one slot for publication.
        presentation: DecodedPicture
        nextIndex:    u64
        matrix:       YuvMatrix = .Bt601
        studioRange:  bool      = true
    }
}

impl Decoder
{
    // Releases the references and decoded surfaces before starting at a new entry point.
    mtd reset()
    {
        .references = ReferenceSlots{}
        for &frame in .frames
        {
            frame[] = PlanarFrame{}
        }

        .nextIndex = 0
    }

    // Decodes one coded frame and returns its presentation, if any.
    //
    // Use [[Vp9.indexPacket]] to split the packet and submit its coded frames in order. Each submission
    // publishes its refresh after decoding succeeds, including within a superframe. A failed
    // submission leaves all previously published references available.
    //
    // The picture borrows decoder storage until the next submission or reset. Keep the
    // decoder in place while using the presentation.
    mtd decodeFrame(bytes: const [..] u8)->const *DecodedPicture? fail
    {
        var bits   = BitReader{bytes: bytes}
        let header = try readFrameHeader(&bits)
        if header.profile != 0
        {
            fail UnsupportedFormatError{"VP9 picture decoder only supports profile 0"}
        }

        if header.kind == .Inter and
           (not header.errorResilient or
            header.lastSignBias or
            header.goldenSignBias or
            header.altSignBias)
        {
            fail UnsupportedFormatError{"VP9 stationary inter decoding needs error resilience and zero reference sign biases"}
        }

        var info = try .references.resolve(&header, .nextIndex)
        if header.kind == .ShowExisting
        {
            return .present(&info)
        }

        if header.kind == .Inter
        {
            let reference = .references.pictures[header.lastReference]
            let frame     = &.frames[reference.surface]
            if info.width != reference.width or info.height != reference.height
            {
                fail UnsupportedFormatError{"VP9 stationary inter decoding needs an unscaled reference"}
            }

            if frame.matrix != .matrix or frame.studioRange != .studioRange
            {
                fail UnsupportedFormatError{"VP9 stationary inter decoding needs unchanged color settings"}
            }

            try readStationaryPicture(&bits, &header, &info)
            info.surface = reference.surface
        }
        else
        {
            let layout = try readIntraFrameLayout(&bits, &header)
            let frame  = #move try decodeIntraPicture(bytes, &layout)
            .matrix      = frame.matrix
            .studioRange = frame.studioRange
            info.surface = .freeSurface()
            .frames[info.surface] = #move frame
        }

        .references.refresh(header.refreshFrameFlags, &info)
        .nextIndex += 1
        return header.showFrame ? .present(&info) : null
    }

    private mtd present(info: const *ReferencePicture)->const *DecodedPicture
    {
        .presentation.info    = info[]
        .presentation.surface = &.frames[info.surface]
        return &.presentation
    }

    private mtd const freeSurface()->u8
    {
        for index in .frames.count where not .references.retainsSurface(cast(u8, index))
        {
            return cast(u8, index)
        }

        unreachable
    }
}
