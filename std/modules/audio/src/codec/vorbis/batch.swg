//! Format: Vorbis packets of one Ogg page decoded at the same time.
//! Supported: Pages of many complete packets, whose first packet of each part only gives its overlap.
//! Not supported: Packets that span pages, which decode in order.
//! Role: This file owns the parallel decoding of the packets of a page.
//
#global #[Swag.StrictSafety]
#global namespace Vorbis

using Core, Core.Math

// Offsets of one complete packet within its Ogg page body.
internal struct PagePacketSpan
{
    begin, end: u32
}

// Decodes the packets of one part of a page, apart from the other parts.
internal struct PageWorker
{
    decoder:    PacketDecoder
    begin, end: u64     // Packets of the part, after the one that only gives its overlap.
    error:      Swag.Error
}

internal impl PageWorker
{
    // Decodes the part, and keeps the error that stops it.
    mtd run(body: [..] const u8, packets: [..] const PagePacketSpan)
        where ends .decoder
    {
        catch .decode(body, packets) as ex
        {
            .error.capture(ex)
        }
    }

    // Use one predecessor to reconstruct each worker's overlap without emitting a frame for it.
    mtd decode(body: [..] const u8, packets: [..] const PagePacketSpan) fail
        where ends .decoder
    {
        .decoder.output.clear()
        .decoder.previousSize = 0
        for span in packets[.begin - 1 until .end]
        {
            discard try .decoder.decodeAudioPacket(body[span.begin until span.end])
        }
    }
}

// Decodes the packets of a page with `decoder` and some of `workers`, and appends the samples to the output of `decoder`.
internal func decodeCompletePackets(decoder: *PacketDecoder, workers: [..] PageWorker, body: [..] const u8, packets: [..] const PagePacketSpan)->u64 fail
    where ends decoder.output
    where ends workers
    where decoder.output apart from workers, body, packets
    where workers apart from body, packets
    where lends workers
    where lends body
    where lends packets
{
    var produced = 0_u64
    let lanes    = Math.min(workers.count + 1, Math.max(1_u64, packets.count / 8))
    if lanes == 1
    {
        for span in packets
        {
            produced += try decoder.decodeAudioPacket(body[span.begin until span.end])
        }

        return produced
    }

    let used = workers[until lanes - 1]
    for ref worker, index in used
    {
        worker.begin = packets.count * (index + 1) / lanes
        worker.end   = packets.count * (index + 2) / lanes
        worker.error = {}
    }

    var parts = Swag.lanesOf(used, 1, used.count)
    var jobs: Swag.TaskGroup
    for _ in used.count
    {
        let part = parts.take()
        jobs.spawn(func|part, body, packets|() => part[0].run(body, packets))
    }

    for span in packets[0 until packets.count / lanes]
    {
        produced += try decoder.decodeAudioPacket(body[span.begin until span.end])
    }

    try jobs.join()

    // A failed batch is observed in packet order, independently of which thread finished first.
    for ref worker in used
    {
        try worker.error.raise()
    }

    for ref worker in used
    {
        produced += worker.decoder.output.count / decoder.frameBytes()
        decoder.output.add(worker.decoder.output.toSlice())
    }

    let last = ref used[lanes - 2].decoder
    decoder.previousSize = last.previousSize
    let savedCount = cast(u64, decoder.previousSize) / 2
    for channel in decoder.channels
    {
        Slice.copy(decoder.saved[channel].toSlice()[until savedCount], last.saved[channel].toSlice()[until savedCount])
    }

    return produced
}
