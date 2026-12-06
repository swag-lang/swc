#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

func annexPacket(source: *ByteSource)->Array!{u8} fail
{
    let size = try source.readBigEndian!{u32}()
    var result: Array!{u8}
    result.resize(size)
    try source.readExact(result.toSlice())
    return result
}

func appendAnnexPacket(result: *Array!{u8}, packet: [..] const u8, startCode: [..] const u8)
{
    var offset = 0_u64
    while offset < packet.count
    {
        let size = Math.make32(packet[offset], packet[offset + 1], packet[offset + 2], packet[offset + 3])
        offset += 4
        result.add(startCode)
        result.add(packet[offset until offset + size])
        offset += size
    }
}

// AVC parameter sets and an IDR picture survive Annex B conversion and MP4 playback.
#test
{
    var source = expect ByteSource.openFile(videoFixturePath("ffmpeg-h264-baseline.packets").toString())
    let config = expect annexPacket(ref source)
    let packet = expect annexPacket(ref source)

    let spsSize  = Math.make16(config[6], config[7])
    let ppsCount = 8 + spsSize
    let ppsSize  = Math.make16(config[ppsCount + 1], config[ppsCount + 2])
    const Start: [4] u8 = [0, 0, 0, 1]
    let delimiter = Swag.makeSlice(ref Start[0], Start.count)
    var annex: Array!{u8}
    annex.add(delimiter)
    annex.add(config.toSlice()[8 until 8 + spsSize])
    annex.add(delimiter)
    annex.add(config.toSlice()[ppsCount + 3 until ppsCount + 3 + ppsSize])
    appendAnnexPacket(ref annex, packet.toSlice(), delimiter)

    let converted = expect H264.AnnexBAccessUnit.parse(annex.toSlice())
    Swag.require(converted.hasPicture and converted.isKeyFrame)
    Swag.require(converted.decoderConfig.count == config.count)
    Swag.require(Memory.compare(converted.decoderConfig.storage(), config.storage(), config.count) == 0)

    let path = videoTempPath("annexb-fragmented", "mp4")
    defer discard catch File.delete(path)
    var writer = expect Mp4.FragmentedWriter.create(path, 64, 48, 12_800, converted.decoderConfig.toSlice())
    expect writer.addPacket(EncodedPacket{converted.bytes.toSlice(), 0, 0, 512,
                                          converted.isKeyFrame})
    expect writer.end()

    var reader   = expect Reader.open(path)
    var original = expect Reader.open(videoFixturePath("ffmpeg-h264-baseline.mp4"))
    let actual   = expect reader.decodeFrame(0)
    let expected = expect original.decodeFrame(0)
    Swag.require(actual.byteCount == expected.byteCount)
    Swag.require(Memory.compare(actual.pixels.storage(), expected.pixels.storage(), actual.byteCount) == 0)
}

// Three-byte start codes and trailing zero bytes preserve the original non-IDR packet.
#test
{
    var source = expect ByteSource.openFile(videoFixturePath("ffmpeg-h264-baseline.packets").toString())
    discard expect annexPacket(ref source)
    discard expect annexPacket(ref source)
    let packet = expect annexPacket(ref source)
    const Start: [3] u8 = [0, 0, 1]
    var annex: Array!{u8}
    appendAnnexPacket(ref annex, packet.toSlice(), Swag.makeSlice(ref Start[0], Start.count))
    annex.add(0_u8)
    annex.add(0_u8)

    let converted = expect H264.AnnexBAccessUnit.parse(annex.toSlice())
    Swag.require(converted.hasPicture and not converted.isKeyFrame)
    Swag.require(converted.decoderConfig.isEmpty())
    Swag.require(converted.bytes.count == packet.count)
    Swag.require(Memory.compare(converted.bytes.storage(), packet.storage(), packet.count) == 0)
}

// Slice data partition NAL types 2–4 all identify coded picture data.
#test
{
    const Partitions: [15] u8 = [0, 0, 1, 0x02, 0x80,
                                 0, 0, 1, 0x03, 0x80,
                                 0, 0, 1, 0x04, 0x80]
    let converted = expect H264.AnnexBAccessUnit.parse(Swag.makeSlice(ref Partitions[0], Partitions.count))
    Swag.require(converted.hasPicture and not converted.isKeyFrame)
}

// Broken delimiters, empty NAL units and partial parameter sets are rejected.
#test
{
    const NoStart: [5] u8 = [3, 2, 1, 0x65, 1]
    const Empty:   [7] u8 = [0, 0, 1, 0, 0, 1, 0x65]
    const NoPps:   [8] u8 = [0, 0, 1, 0x67, 0x42, 0, 10, 0]
    const BadNal:  [4] u8 = [0, 0, 1, 0x80]
    var rejected: Swag.Error
    discard catch H264.AnnexBAccessUnit.parse(Swag.makeSlice(ref NoStart[0], NoStart.count)) into rejected
    Swag.require((rejected.value() is InvalidFormatError))
    discard catch H264.AnnexBAccessUnit.parse(Swag.makeSlice(ref Empty[0], Empty.count)) into rejected
    Swag.require((rejected.value() is InvalidFormatError))
    discard catch H264.AnnexBAccessUnit.parse(Swag.makeSlice(ref NoPps[0], NoPps.count)) into rejected
    Swag.require((rejected.value() is InvalidFormatError))
    discard catch H264.AnnexBAccessUnit.parse(Swag.makeSlice(ref BadNal[0], BadNal.count)) into rejected
    Swag.require((rejected.value() is InvalidFormatError))
}

// A parameter-set-only buffer can initialize a writer before the first coded picture arrives.
#test
{
    const Headers: [13] u8 = [0, 0, 1, 0x67, 0x42, 0, 10,
                              0, 0, 1, 0x68, 0xCE, 1]
    let converted = expect H264.AnnexBAccessUnit.parse(Swag.makeSlice(ref Headers[0], Headers.count))
    Swag.require(not converted.hasPicture and not converted.isKeyFrame)
    Swag.require(converted.decoderConfig.count == 18)
    Swag.require(converted.decoderConfig[0] == 1 and converted.decoderConfig[1] == 0x42)
}
