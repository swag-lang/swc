//! Format: Sound packets a container stores in another form than the one their decoder reads.
//! Supported: Bytes taken off the front of every packet, and packets deflated one by one with zlib.
//! Not supported: Both at once, and encryption.
//! Role: This file presents the packets a decoder reads as one stream, so that no reader of a sound has to know about their stored form.
//
#global #[Swag.StrictSafety]
#global internal

using Core, Core.Errors

// Where one packet lies in the presented stream and in the file.
private struct RestoredPacket
{
    offset:       u64     // Presented offset of its first byte.
    byteSize:     u32     // Presented size in bytes.
    storedOffset: u64
    storedSize:   u32
}

// Presents restored packets one after the other as contiguous bytes.
struct RestoredPackets
{
    entries:    Array!{RestoredPacket}
    prefix:     Array!{u8}     // Bytes put back before every packet.
    isDeflated: bool
    count:      u64     // Presented bytes.
}

impl RestoredPackets
{
    // Indexes `packets`, which address the file, and gives the same packets in `presented`, addressing the presented stream.
    func create(packets: [..] const SoundPacket, options: PacketStreamOptions, fileSize: u64, presented: *Array!{SoundPacket})->RestoredPackets fail
        where ends presented
    {
        let sizes = options.inflatedSizes
        if options.layout or (sizes.count and (options.packetPrefix.count or sizes.count != packets.count))
        {
            fail BadParameterError{"sound packets need one restoration, and a size for each when they are deflated"}
        }

        var result: #returntype
        result.prefix.add(options.packetPrefix)
        result.isDeflated = sizes.count != 0
        result.entries.reserve(packets.count)
        var moved: Array!{SoundPacket}
        moved.reserve(packets.count)
        for stored, position in packets
        {
            var packet: SoundPacket = stored
            if not stored.byteSize
            {
                moved.add(packet)
                continue
            }

            if stored.sourceOffset > fileSize or stored.byteSize > fileSize - stored.sourceOffset
            {
                fail InvalidFormatError{"sound packet runs past the end of its source file"}
            }

            let size = result.isDeflated ? cast(u64, sizes[position]) : result.prefix.count + stored.byteSize
            if not size or size > Swag.U32.Max or result.count > Swag.U64.Max - size
            {
                fail InvalidFormatError{"sound packet does not restore to a valid size"}
            }

            packet.sourceOffset = result.count
            packet.byteSize     = cast(u32, size)
            result.entries.add({result.count, packet.byteSize, stored.sourceOffset, stored.byteSize})
            moved.add(packet)
            result.count += size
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

    // Returns where the file stores the packet that the presented stream has at `offset`.
    mtd const storedOffset(offset: u64)->u64 => .entries[.entryAt(offset)].storedOffset

    // Fills `buffer` with the bytes of a deflated packet from `skipped` on.
    private mtd const readDeflated(stored: *ByteSource, entry: RestoredPacket, skipped: u64, buffer: [..] u8) fail
    {
        var compressed: Array!{u8}
        compressed.resize(entry.storedSize)
        try stored.readStored(entry.storedOffset, compressed.toSlice())
        let content = try inflateSoundPacket(compressed.toSlice(), entry.byteSize)
        if content.count != entry.byteSize
        {
            fail InvalidFormatError{"deflated sound packet changed after it was indexed"}
        }

        Slice.copy(buffer, content.toSlice()[skipped until skipped + buffer.count])
    }
}

impl IByteLayout for RestoredPackets
{
    mtd const impl size()->u64 => .count

    mtd const impl read(stored: *ByteSource, offset: u64, buffer: [..] u8) fail
    {
        if not buffer.count
        {
            return
        }

        Swag.assert(offset + buffer.count <= .count)
        var index = .entryAt(offset)
        var done  = 0_u64
        while done < buffer.count
        {
            let entry   = .entries[index]
            let skipped = offset + done - entry.offset
            var part    = buffer[done until done + Math.min(entry.byteSize - skipped, buffer.count - done)]
            if .isDeflated
            {
                try .readDeflated(stored, entry, skipped, part)
            }
            else
            {
                let prefixed = Math.min(.prefix.count - Math.min(skipped, .prefix.count), part.count)
                if prefixed
                {
                    Slice.copy(part[until prefixed], .prefix.toSlice()[skipped until skipped + prefixed])
                }

                if prefixed < part.count
                {
                    try stored.readStored(entry.storedOffset + skipped + prefixed - .prefix.count, part[prefixed until])
                }
            }

            done  += part.count
            index += 1
        }
    }
}

// Returns the content of a packet a container deflated with zlib, which holds at most `maxSize` bytes.
func inflateSoundPacket(stored: [..] const u8, maxSize: u64)->Array!{u8} fail
{
    var codec: Compress.ZLib
    return try codec.decompress(stored, maxOutputSize: maxSize)
}
