//! Format: VP9 packet and superframe index.
//! Supported: Single frames and indexed superframes of one through eight frames.
//! Role: Separates coded frames without copying their payloads.
//
#global #[Swag.StrictSafety]
#global namespace Vp9
#global internal

using Core.Errors

struct PacketIndex
{
    frameCount: u32
    frameSizes: [8] u64
}

func indexPacket(bytes: [..] const u8)->PacketIndex fail
{
    if not bytes.count
    {
        fail InvalidFormatError{"VP9 packet has no frame data"}
    }

    var packet: PacketIndex
    packet.frameCount    = 1
    packet.frameSizes[0] = bytes.count
    let marker = bytes[bytes.count - 1]
    if (marker & 0xE0) != 0xC0
    {
        return packet
    }

    let frameCount = cast(u32, (marker & 7) + 1)
    let sizeBytes  = cast(u64, ((marker >> 3) & 3) + 1)
    let indexSize  = 2 + cast(u64, frameCount) * sizeBytes

    // A regular payload can end in a marker byte. The matching start marker identifies the index.
    if bytes.count < indexSize or bytes[bytes.count - indexSize] != marker
    {
        return packet
    }

    let payloadSize = bytes.count - indexSize
    var position    = payloadSize + 1
    var remaining   = payloadSize
    packet.frameCount = frameCount
    for frame in frameCount
    {
        var size: u64
        for byte in sizeBytes
        {
            size |= cast(u64, bytes[position + byte]) << (8 * byte)
        }

        if not size or size > remaining
        {
            fail InvalidFormatError{"VP9 superframe index needs positive frame sizes within the packet payload"}
        }

        packet.frameSizes[frame] = size
        position  += sizeBytes
        remaining -= size
    }

    return packet
}
