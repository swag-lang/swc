#global #[Swag.StrictSafety]

using Core

impl Voice
{
    mtd decodedBytesPerFrame()->u64
    {
        var bytesPerSample = 2_u64
        switch .requestedEncoding
        {
        case .Pcm8:  bytesPerSample = 1
        case .Pcm16: bytesPerSample = 2
        case .Pcm24: bytesPerSample = 3
        case .Pcm32, .Float32: bytesPerSample = 4
        default:     break
        }

        return bytesPerSample * .file!.channelCount
    }

    // Returns the capacity of one decoded buffer: the streaming size, or the largest packet of the
    // source when one decodes to more than that, since a packet is never split across buffers.
    mtd decodedBufferCapacity()->u64
    {
        if .decodedCapacity
        {
            return .decodedCapacity
        }

        let file = unwrap .file
        var largestPacketFrames = 0_u64
        if file.usesPacketCodec()
        {
            for packet in file.packets.toSlice()
            {
                largestPacketFrames = Math.max(largestPacketFrames, cast(u64, packet.sampleFrameCount))
            }
        }

        // The streaming size is one for PCM16. Wider samples last as long.
        let sampleBytes = .decodedBytesPerFrame() / file.channelCount
        .decodedCapacity = Math.max(DecodedBufferSize * Math.max(sampleBytes, 2) / 2, largestPacketFrames * .decodedBytesPerFrame())
        return .decodedCapacity
    }

    // Keeps one submitted buffer near 100 ms. With the backend maintaining two queued buffers,
    // this is enough scheduling margin without letting decoded audio run far ahead of transport
    // commands or the picture clock.
    mtd decodedFillSize()->u64
    {
        let file        = unwrap .file
        let bytesPerFrame = .decodedBytesPerFrame()
        var targetBytes   = Math.max(cast(u64, file.sampleRate) / 10 * bytesPerFrame, 1)
        if file.usesPacketCodec()
        {
            let firstPacket = file.packets[Math.min(.streamPacketIdx, file.packets.count - 1)]
            targetBytes = Math.max(targetBytes, cast(u64, firstPacket.sampleFrameCount) * bytesPerFrame)
        }

        return Math.min(targetBytes, .decodedBufferCapacity())
    }
}
