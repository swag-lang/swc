//! Format: Uncompressed sound whose channels are stored in another order than that of WAVE.
//! Supported: Frames of fixed-width samples, and groups of ADPCM packets with one packet for each channel.
//! Not supported: Packets that code several channels together.
//! Role: This file presents the frames with their channels in WAVE order, so that no reader of a sound has to know about the stored order.
//
#global #[Swag.StrictSafety]
#global internal

using Core, Core.Errors

// Where the bytes of one packet are in the presented stream and in the file.
private struct ReorderedPacket
{
    offset:       u64
    storedOffset: u64
    byteSize:     u32
}

// Presents the packets one after the other, with the channels of every frame in another order.
struct ReorderedFrames
{
    entries:  Array!{ReorderedPacket}
    order:    Array!{u8}     // The stored channel for each presented one.
    unitSize: u32            // Bytes that belong to one channel before the next one comes.
    count:    u64            // Presented bytes.
}

impl ReorderedFrames
{
    // Indexes `packets`, which address the file, and gives the same packets in `presented`, addressing the presented stream.
    //
    // Fails when `order` does not name each of the `channels` once, or when a packet ends inside a frame.
    func create(packets: [..] const SoundPacket, order: [..] const u8, unitSize, channels: u32, fileSize: u64, presented: *Array!{SoundPacket})->ReorderedFrames fail
        where ends presented
    {
        if order.count != channels
        {
            fail BadParameterError{"channel order must name every channel once"}
        }

        for channel in channels where not Slice.contains(order, cast(u8, channel))
        {
            fail BadParameterError{"channel order must name every channel once"}
        }

        var result: #returntype
        result.order.add(order)
        result.unitSize = unitSize
        result.entries.reserve(packets.count)
        let frameSize = cast(u64, unitSize) * channels
        var moved: Array!{SoundPacket}
        moved.reserve(packets.count)
        for stored in packets
        {
            var packet: SoundPacket = stored
            if not stored.byteSize
            {
                packet.sourceOffset = 0
                moved.add(packet)
                continue
            }

            if stored.byteSize % frameSize or
               stored.sourceOffset > fileSize or
               stored.byteSize > fileSize - stored.sourceOffset
            {
                fail InvalidFormatError{"sound packet has incomplete frames, or runs past the end of its source file"}
            }

            packet.sourceOffset = result.count
            result.entries.add({result.count, stored.sourceOffset, stored.byteSize})
            moved.add(packet)
            result.count += stored.byteSize
        }

        deref presented = #move moved
        return result
    }

    // Returns the index of the packet that holds the presented byte at `offset`.
    private mtd const entryAt(offset: u64)->u64
    {
        var low  = 0_u64
        var high = .entries.count
        while low + 1 < high
        {
            let middle = low + (high - low) / 2
            if .entries[middle].offset <= offset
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

    // Fills `buffer` with bytes of one packet, from `skipped` on.
    private mtd const readPart(stored: *ByteSource, entry: ReorderedPacket, skipped: u64, buffer: [..] u8, frames: *Array!{u8}) fail
    {
        let frameSize = cast(u64, .unitSize) * .order.count
        let first     = skipped / frameSize * frameSize
        let end       = (skipped + buffer.count + frameSize - 1) / frameSize * frameSize
        frames.resize(end - first)
        try stored.readStored(entry.storedOffset + first, frames.toSlice())

        // A read can start and end inside a unit.
        var done = 0_u64
        while done < buffer.count
        {
            let position = skipped - first + done
            let inFrame  = position % frameSize
            let inUnit   = inFrame % .unitSize
            let source   = position - inFrame + cast(u64, .order[inFrame / .unitSize]) * .unitSize + inUnit
            let size     = Math.min(.unitSize - inUnit, buffer.count - done)
            for index in size
            {
                buffer[done + index] = frames[source + index]
            }

            done += size
        }
    }
}

impl IByteLayout for ReorderedFrames
{
    mtd const impl size()->u64 => .count

    mtd const impl read(stored: *ByteSource, offset: u64, buffer: [..] u8) fail
    {
        const PartSize = 64 * 1024_u64
        if not buffer.count
        {
            return
        }

        Swag.assert(offset + buffer.count <= .count)
        var frames: Array!{u8}
        var index = .entryAt(offset)
        var done  = 0_u64
        while done < buffer.count
        {
            let entry   = .entries[index]
            let skipped = offset + done - entry.offset
            let left    = entry.byteSize - skipped
            let size    = Math.min(Math.min(left, buffer.count - done), PartSize)
            try .readPart(stored, entry, skipped, buffer[done until done + size], ref frames)
            done  += size
            index += cast(u64, size == left)
        }
    }
}
