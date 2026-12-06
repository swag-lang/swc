//! Format: VP9 Profile 0 intra and show-existing frames.
//! Role: Owns decoded surfaces and refreshes the reference map in coded order.
//
#global namespace Vp9
#global internal

using Core.Errors

struct DecodedPicture
{
    info:  ReferencePicture
    frame: PlanarFrame
}

struct Decoder
{
    private
    {
        references: ReferenceSlots
        frames:     [9] DecodedPicture     // Eight references plus one slot for publication.
        nextIndex:  u64
    }
}

impl Decoder
{
    // Releases the references and decoded surfaces before starting at a new entry point.
    mtd reset()
    {
        .references = ReferenceSlots{}
        for &picture in .frames
        {
            picture[] = DecodedPicture{}
        }

        .nextIndex = 0
    }

    // Decodes one coded frame and returns its presentation, if any.
    //
    // Use [[Vp9.indexPacket]] to split the packet and submit its coded frames in order. Each submission
    // publishes its refresh after decoding succeeds, including within a superframe. A failed
    // submission leaves all previously published references available.
    //
    // The returned picture borrows decoder storage until the next submission or reset.
    mtd decodeFrame(bytes: const [..] u8)->const *DecodedPicture? fail
    {
        var bits   = BitReader{bytes: bytes}
        let header = try readFrameHeader(&bits)
        if header.profile != 0
        {
            fail UnsupportedFormatError{"VP9 picture decoder only supports profile 0"}
        }

        if header.kind == .ShowExisting
        {
            let info = try .references.resolve(&header, .nextIndex)
            for &picture in .frames where picture.info.width and picture.info.decodeIndex == info.decodeIndex
            {
                return picture
            }

            unreachable
        }

        if header.kind == .Inter
        {
            fail UnsupportedFormatError{"VP9 picture decoder does not support inter-coded pictures"}
        }

        let info   = try .references.resolve(&header, .nextIndex)
        let layout = try readIntraFrameLayout(&bits, &header)
        let frame  = #move try decodeIntraPicture(bytes, &layout)
        for &picture in .frames where not picture.info.width or not .references.retains(picture.info.decodeIndex)
        {
            picture.info  = info
            picture.frame = #move frame
            .references.refresh(header.refreshFrameFlags, &info)
            .nextIndex += 1
            return header.showFrame ? picture : null
        }

        unreachable
    }
}
