#global #[Swag.StrictSafety]
#global namespace RealVideo
#global internal

using Core, Core.Errors

// Legacy Matroska muxers can stamp B pictures after their future reference. The codec's
// wrapping millisecond clock restores their presentation time relative to that reference.
struct Clock
{
    anchorTime:  s64
    anchorClock: s32
    hasAnchor:   bool
    pastTime:    s64     // Container time of the reference before that one.
    hasPast:     bool
}

impl Clock
{
    // Returns when the picture of a packet is shown. A damaged packet keeps the time of its container.
    mtd presentationTime(data, prefix: [..] const u8, containerTime: s64)->s64 fail
    {
        let length = data.count + prefix.count
        let header = length ? 1 + (cast(u64, packetByte(data, prefix, 0)) + 1) * 8 : 0
        if length < header + 4
        {
            // It may have been the reference that the next pictures count from.
            .hasAnchor = false
            .hasPast   = false
            return containerTime
        }

        var value = 0_u32
        for i in 4_u64
        {
            value = (value << 8) | cast(u32, packetByte(data, prefix, header + i))
        }

        let kind  = (value >> 29) & 3
        let clock = cast(s32, ((value >> 6) & 8191))
        if kind != 3
        {
            .pastTime    = .anchorTime
            .hasPast     = .hasAnchor
            .anchorTime  = containerTime
            .anchorClock = clock
            .hasAnchor   = true
            return containerTime
        }

        if not .hasAnchor
        {
            return containerTime
        }

        let behind     = (.anchorClock - clock + 8192) & 8191
        let correction = cast(s64, behind) * 1_000_000
        if .anchorTime < Swag.S64.Min + correction
        {
            fail InvalidFormatError{"RealVideo picture timestamp is outside the supported range"}
        }

        // A B picture is shown between its references, unless one of the clocks is damaged.
        let time = .anchorTime - correction
        return .hasPast and time <= .pastTime ? containerTime : time
    }
}

private func packetByte(data, prefix: [..] const u8, at: u64)->u8 => at < prefix.count ? prefix[at] : data[at - prefix.count]
