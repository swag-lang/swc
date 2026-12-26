//! Format: FITS PLIO_1 pixel-list tiles.
//! Role: Packs nonnegative image labels into big-endian IRAF line lists.

#global #[Swag.StrictSafety]
#global namespace Fits
#global private

using Swag, Core, Core.Errors

const PlioHeaderWords = 7_u64
const PlioRunMax      = 4095_u64

#[Swag.Inline]
func plioCommand(packet: *Array!{u16}, code: u16)
{
    packet.add(Math.nativeToBigEndian(code))
}

func appendPlioRuns(packet: *Array!{u16}, count: u64, opcode: u16)
{
    var remaining = count
    while remaining > PlioRunMax
    {
        plioCommand(packet, opcode | 4095)
        remaining -= PlioRunMax
    }

    if remaining
    {
        plioCommand(packet, opcode | cast(u16, remaining))
    }
}

func encodePlioRuns!{Sample, Step: u64}(packet: *Array!{u16}, input: [..] const u8, count: u64)
{
    const Bytes = Step * #sizeof(Sample)
    var cursor: u64
    var currentLabel = 1_s32
    while cursor < count
    {
        var first = cursor
        while first < count and not Slice.loadAt!{Sample}(input, first * Bytes)
        {
            first += 1
        }

        if first == count
        {
            // PLIO fills an unlisted suffix with zeros.
            return
        }

        let label = Slice.loadAt!{Sample}(input, first * Bytes)
        var end   = first + 1
        while end < count and Slice.loadAt!{Sample}(input, end * Bytes) == label
        {
            end += 1
        }

        var gap = first - cursor
        let run = end - first
        cursor = end
        let difference = cast(s32, label) - currentLabel
        currentLabel = cast(s32, label)
        if difference
        {
            if difference >= -4095 and difference <= 4095
            {
                let update = (difference > 0 ? 0x2000_u16 : 0x3000_u16) | cast(u16, Math.abs(difference))
                if run == 1 and not gap
                {
                    plioCommand(packet, update | 0x4000)
                    continue
                }

                plioCommand(packet, update)
            }
            else
            {
                let value = cast(u16, label)
                plioCommand(packet, 0x1000 | (value & 4095))
                plioCommand(packet, value >> 12)
            }
        }

        if run == 1 and gap
        {
            while gap >= PlioRunMax
            {
                plioCommand(packet, 4095)
                gap -= PlioRunMax
            }

            plioCommand(packet, 0x5000 | cast(u16, gap + 1))
        }
        else
        {
            appendPlioRuns(packet, gap, 0)
            appendPlioRuns(packet, run, 0x4000)
        }
    }
}

internal func encodePlio(packet: *Array!{u16}, input: [..] const u8, count, planes, bytes: u64) fail
    where ends packet
{
    packet.clear()
    packet.resize(PlioHeaderWords)
    if bytes == 1
    {
        if planes == 1
        {
            encodePlioRuns!{u8, 1}(packet, input, count)
        }
        else
        {
            encodePlioRuns!{u8, 3}(packet, input, count)
        }
    }
    else
    {
        if planes == 1
        {
            encodePlioRuns!{u16, 1}(packet, input, count)
        }
        else
        {
            encodePlioRuns!{u16, 3}(packet, input, count)
        }
    }

    let words = packet.count
    if words > 0x3FFF_FFFF
    {
        fail UnsupportedFormatError{"FITS PLIO tile exceeds its line list length range"}
    }

    let header = packet.toSlice()[until PlioHeaderWords]
    Slice.clear(header)
    header[1] = Math.nativeToBigEndian(cast(u16, PlioHeaderWords))
    header[2] = Math.nativeToBigEndian(0xFF9C_u16)
    header[3] = Math.nativeToBigEndian(cast(u16, words & 0x7FFF))
    header[4] = Math.nativeToBigEndian(cast(u16, words >> 15))
}
