#global #[Swag.StrictSafety]
#global internal

using Core

// Returns the packet identifier of the packet, or of the track of a program map, at `at`.
func videoPacketPid(bytes: [..] const u8, at: u64)->u32 => cast(u32, Math.make16(bytes[at + 1], bytes[at + 2])) & 0x1FFF

// Rewrites the stream type of a track in every program map of a stream that ffmpeg wrote, with its checksum.
func videoRetypeTrack(bytes: *Array!{u8}, pid: u32, kind: u8)
{
    var at = 0_u64
    while at < bytes.count
    {
        if videoPacketPid(bytes.toSlice(), at) == 0x1000
        {
            let section = at + 5
            let size    = 3 + (((cast(u64, bytes[section + 1]) & 15) << 8) | bytes[section + 2])
            var entry   = section + 12 + (((cast(u64, bytes[section + 10]) & 15) << 8) | bytes[section + 11])
            while entry < section + size - 4
            {
                if videoPacketPid(bytes.toSlice(), entry) == pid
                {
                    bytes[entry] = kind
                }

                entry += 5 + (((cast(u64, bytes[entry + 3]) & 15) << 8) | bytes[entry + 4])
            }

            let checksum = MpegTs.sectionChecksum(bytes.toSlice()[section until section + size - 4])
            for index in 4_u64
            {
                bytes[section + size - 4 + index] = cast(u8, ((checksum >> (24 - 8 * cast(u32, index))) & 255))
            }
        }

        at += 188
    }
}
