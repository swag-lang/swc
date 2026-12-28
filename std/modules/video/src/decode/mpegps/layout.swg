//! Format: Elementary streams inside an MPEG program stream.
//! Supported: Random access to the payloads of one stream as contiguous bytes, and the times stated along them.
//! Not supported: This file does not interpret elementary stream bytes.
//! Role: This file maps elementary stream offsets onto the packets that store them.
//
#global #[Swag.StrictSafety]
#global namespace MpegPs
#global internal

using Core, Core.Errors

// The payload of one packet, or of several that follow one another without a header.
private struct Extent
{
    start:  u64     // Position in the elementary stream.
    stored: u64     // Position in the source.
}

// Presents the packets of one stream as contiguous bytes.
#[Swag.NoCopy]
struct StreamLayout
{
    streamId: u8
    marks:    Array!{Mpeg2.TimeMark}     // Times stated along the stream, in stream order.
    extents:  Array!{Extent}
    count:    u64     // Bytes of the elementary stream.
    samples:  u8      // Description of linear PCM samples, from the first packet.
}

impl StreamLayout
{
    // Takes the next packet of the stream.
    mtd append(packet: Packet)
        where ends .extents
        where ends .marks
    {
        if not .count
        {
            .samples = packet.samples
        }
        else if packet.samples != .samples
        {
            // A track plays samples of one kind. The others leave a gap.
            return
        }

        if packet.hasTime
        {
            // Nanoseconds, from ticks of a ninetieth of a millisecond.
            .marks.add({.count, packet.time * 100_000 / 9, packet.epoch})
        }

        let isAdjacent = .extents.count != 0 and .extents.back().stored + (.count - .extents.back().start) == packet.offset
        if not isAdjacent
        {
            .extents.add({.count, packet.offset})
        }

        .count += packet.size
    }

    // Returns the last extent that starts at or before `offset`.
    private mtd const extentAt(offset: u64)->u64
    {
        var low  = 0_u64
        var high = .extents.count
        while high - low > 1
        {
            let middle = low + (high - low) / 2
            if .extents[middle].start <= offset
            {
                low = middle
            }
            else
            {
                high = middle
            }
        }

        return low
    }

    // Returns the place in the file of the byte `offset` of the stream.
    mtd const storedAt(offset: u64)->u64
    {
        let extent = .extents[.extentAt(offset)]
        return extent.stored + (offset - extent.start)
    }
}

impl IByteLayout for StreamLayout
{
    mtd const impl size()->u64 => .count

    mtd const impl read(stored: *ByteSource, offset: u64, buffer: [..] u8) fail
    {
        var done  = 0_u64
        var index = .extentAt(offset)
        while done < buffer.count
        {
            let extent = .extents[index]
            let end    = index + 1 < .extents.count ? .extents[index + 1].start : .count
            let at     = offset + done
            let count  = Math.min(end - at, buffer.count - done)
            try stored.readStored(extent.stored + (at - extent.start), buffer[done until done + count])
            done  += count
            index += 1
        }
    }
}

// Presents a stream during the pass that indexes it, which `cancel` ends.
#[Swag.NoCopy]
struct IndexedLayout
{
    #[Swag.View]
    stream: *const StreamLayout
    #[Swag.View]
    cancel: maybe *u32
}

impl IByteLayout for IndexedLayout
{
    mtd const impl size()->u64 => .stream.count

    mtd const impl read(stored: *ByteSource, offset: u64, buffer: [..] u8) fail
    {
        try checkCancelled(.cancel)
        try .stream.IByteLayout.read(stored, offset, buffer)
    }
}
