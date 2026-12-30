#global #[Swag.StrictSafety]
//! Format: Elementary streams inside an MPEG-2 transport stream.
//! Supported: Random access to the bytes of one packet identifier, or of several that follow each other, as a contiguous stream.
//! Not supported: This file does not interpret elementary stream bytes.
//! Role: This file maps elementary stream offsets onto stored packets with a sparse table.
//
#global namespace MpegTs
#global internal

using Core, Core.Errors

// Elementary stream bytes between two entries of the table: the most a read walks over in vain.
private const CheckpointBytes = 16 * 1024_u64

// A packet from which the elementary stream can be read again.
private struct Checkpoint
{
    offset:    u64     // Elementary stream offset of the first byte the walk delivers.
    packet:    u64     // Offset of the packet in the stored bytes.
    remaining: u32     // Bytes left in the PES packet it continues.
}

// The stream goes on in the packets of another identifier.
private struct TrackMove
{
    packet: u64     // Offset of the first packet it can lie in.
    pid:    u32
}

// Presents the elementary stream of one packet identifier as contiguous bytes.
//
// The first walk over the file records one entry every few packets. Reading a range then walks
// from the entry before it with the same code, so both walks agree on every byte.
#[Swag.NoCopy]
struct ElementaryLayout
{
    pid:         u32
    extension:   u8     // See `PayloadReader.extension`.
    framing:     Framing
    storedSize:  u64
    count:       u64     // Elementary stream bytes delivered so far.
    checkpoints: Array!{Checkpoint}
    moves:       Array!{TrackMove}
}

impl ElementaryLayout
{
    // Goes on with the packets of `pid` from offset `packet` of the stored bytes.
    mtd moveTo(pid: u32, packet: u64)
        where ends .moves
    {
        .moves.add({packet, pid})
    }

    // Returns the identifier of the packets the stream ends in.
    mtd const lastPid()->u32 => .moves.isEmpty() ? .pid : .moves.back().pid

    // Returns a packet at or shortly before the one that holds the byte at `offset`.
    mtd const packetBefore(offset: u64)->u64 => .checkpoints[.checkpointsUntil(offset) - 1].packet

    // Returns the offset of a byte stored at or shortly before packet `position`.
    mtd const offsetBefore(position: u64)->u64
    {
        var low  = 0_u64
        var high = .checkpoints.count
        while low < high
        {
            let middle = low + (high - low) / 2
            if .checkpoints[middle].packet <= position
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        return low ? .checkpoints[low - 1].offset : 0
    }

    // Records bytes delivered by the first walk.
    mtd append(span: PayloadSpan)
        where ends .checkpoints
    {
        if .checkpoints.isEmpty() or .count - .checkpoints.backPtr().offset >= CheckpointBytes
        {
            .checkpoints.add({.count, span.resumeAt, span.remaining})
        }

        .count += span.bytes.count
    }

    // Returns the number of entries at or before `offset`.
    private mtd const checkpointsUntil(offset: u64)->u64
    {
        var low  = 0_u64
        var high = .checkpoints.count
        while low < high
        {
            let middle = low + (high - low) / 2
            if .checkpoints[middle].offset <= offset
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        return low
    }
}

impl IByteLayout for ElementaryLayout
{
    mtd const impl size()->u64 => .count

    mtd const impl read(stored: *ByteSource, offset: u64, buffer: [..] u8) fail
    {
        if not buffer.count
        {
            return
        }

        const MinChunkBytes = 4 * 1024_u64
        const MaxChunkBytes = 1024 * 1024_u64

        Swag.assert(offset + buffer.count <= .count)
        let first = .checkpoints[.checkpointsUntil(offset) - 1]
        let after = .checkpointsUntil(offset + buffer.count - 1)
        let limit = after < .checkpoints.count ? .checkpoints[after].packet + .framing.stride + 1 : .storedSize

        // The packets of a sound stream lie far apart: read no further than the range needs.
        var packets = PacketReader{framing: .framing, storedSize: .storedSize, position: first.packet}
        packets.chunkBytes = Math.clamp(limit - Math.min(first.packet, limit), MinChunkBytes, MaxChunkBytes)

        var payload = PayloadReader{extension: .extension}
        payload.resume(first.remaining)

        var pid  = .pid
        var move = 0_u64
        while move < .moves.count and .moves[move].packet <= first.packet
        {
            pid  = .moves[move].pid
            move += 1
        }

        var position = first.offset
        var done     = 0_u64
        while done < buffer.count
        {
            let next = try packets.next(stored)
            if not next.hasPacket
            {
                fail InvalidFormatError{"MPEG transport stream changed after it was indexed"}
            }

            let packet = next.packet
            while move < .moves.count and .moves[move].packet <= packet.position
            {
                pid     = .moves[move].pid
                payload = {extension: .extension}
                move    += 1
            }

            var span: PayloadSpan
            if packet.pid != pid or not payload.accept(ref packet, packets.resyncs, ref span)
            {
                continue
            }

            let end = position + span.bytes.count
            if end > offset
            {
                let skipped = offset + done - position
                let count   = Math.min(span.bytes.count - skipped, buffer.count - done)
                Slice.copy(buffer[done until done + count], span.bytes[skipped until skipped + count])
                done += count
            }

            position = end
        }
    }
}
