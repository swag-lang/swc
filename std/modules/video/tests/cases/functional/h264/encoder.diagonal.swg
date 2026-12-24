#global private

using Swag, Core, Pixel

private func requireDiagonalInterior(decoded: *const PlanarFrame, moved: *const Nv12Frame)
{
    let expectedY = moved.luma()
    for row in 16_u64 until 128
    {
        let at = row * 128 + 16
        Swag.require(Memory.compare(decoded.luma.storage() + at,
                                    expectedY.buffer + at,
                                    112) == 0)
    }

    let expectedUv = moved.chroma()
    for row in 8_u64 until 64
    {
        for column in 8_u64 until 64
        {
            let at = row * 64 + column
            let uv = row * 128 + column * 2
            Swag.require(decoded.chromaB[at] == expectedUv[uv] and
                         decoded.chromaR[at] == expectedUv[uv + 1])
        }
    }
}

// A tile translated twice by 16x8 pixels copies reconstructed luma/chroma exactly
// in its interior across Reader-decoded references and slice boundaries.
#test
{
    for count in [1_u32, 4]
    {
        let path = videoTempPath("h264-diagonal-motion", "mp4")
        defer discard catch File.delete(path)
        let source  = expect h264TexturedFrame(128, 128)
        var encoder = expect H264.Encoder.create(128, 128, quantizationQp: 0, sliceCount: count)
        var writer  = expect Mp4.FragmentedWriter.create(path, 128, 128, 90_000, encoder.decoderConfig())
        expect writer.addPacket(expect encoder.encode(ref source, 0, 3_000))
        expect writer.flush()
        var decodedSource: Nv12Frame
        scope
        {
            var reader = expect Reader.open(path)
            var decoded: PlanarFrame
            expect reader.decodeFramePlanesInto(ref decoded, 0)
            decodedSource.setDecoded(ref decoded)
        }

        var moved: Nv12Frame
        moved.setDisplaced(ref decodedSource)
        let packet = expect encoder.encode(ref moved, 3_000, 3_000)
        Swag.require(packet.bytes.count < 7_000)
        expect writer.addPacket(packet)
        expect writer.flush()
        var firstDecoded: Nv12Frame
        scope
        {
            var prefix = expect Reader.open(path)
            var picture: PlanarFrame
            expect prefix.decodeFramePlanesInto(ref picture, 1)
            requireDiagonalInterior(ref picture, ref moved)
            firstDecoded.setDecoded(ref picture)
        }

        var movedAgain: Nv12Frame
        movedAgain.setDisplaced(ref firstDecoded)
        let second = expect encoder.encode(ref movedAgain, 6_000, 3_000)
        Swag.require(second.bytes.count < 4_000)
        expect writer.addPacket(second)
        expect writer.end()
        var reader = expect Reader.open(path)
        var decoded: PlanarFrame
        expect reader.decodeFramePlanesInto(ref decoded, 2)
        requireDiagonalInterior(ref decoded, ref movedAgain)
    }
}
