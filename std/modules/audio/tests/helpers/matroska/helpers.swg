#global #[Swag.StrictSafety]
#global internal

using Swag, Core

enum PacketStorage
{
    Plain
    Stripped
    Deflated
}

func addElement(target: *Array!{u8}, id: [..] const u8, content: [..] const u8)
    where ends target.buffer
{
    target.add(id)
    var size: [8] u8
    Math.writeBigEndian(size, 0, cast(u64, content.count) | 0x0100_0000_0000_0000)
    target.add(size)
    target.add(content)
}

// Returns a Matroska file of one track entry and one cluster, with times in milliseconds.
func matroskaOf(track, cluster: [..] const u8)->Array!{u8}
{
    var info, tracks, segment, header, result: Array!{u8}
    addElement(ref info, [0x2A, 0xD7, 0xB1], [0x0F, 0x42, 0x40])
    addElement(ref segment, [0x15, 0x49, 0xA9, 0x66], info.toSlice())
    addElement(ref tracks, [0xAE], track)
    addElement(ref segment, [0x16, 0x54, 0xAE, 0x6B], tracks.toSlice())
    addElement(ref segment, [0x1F, 0x43, 0xB6, 0x75], cluster)
    addElement(ref header, [0x42, 0x82], cast([..] const u8, "matroska"))
    addElement(ref result, [0x1A, 0x45, 0xDF, 0xA3], header.toSlice())
    addElement(ref result, [0x18, 0x53, 0x80, 0x67], segment.toSlice())
    return result
}

// Returns the AC-3 fixture as a Matroska file, with half a second of silence after its third packet.
func dolbyInMatroska(storage: PacketStorage)->Array!{u8} fail
{
    const FrameMilliseconds = 32_u64
    let path   = audioGetTestFixturePath("ac3-5.1-48000.ac3")
    let bytes  = try File.readAllBytes(path)
    let native = try SoundFile.load(path)

    var setup, audio, track: Array!{u8}
    addElement(ref track, [0xD7], [1])
    addElement(ref track, [0x73, 0xC5], [1])
    addElement(ref track, [0x83], [2])
    addElement(ref track, [0x86], cast([..] const u8, "A_AC3"))
    addElement(ref audio, [0xB5], [0x47, 0x3B, 0x80, 0x00])
    addElement(ref audio, [0x9F], [6])
    addElement(ref track, [0xE1], audio.toSlice())
    if storage != .Plain
    {
        addElement(ref setup, [0x42, 0x54], [storage == .Stripped ? 3_u8 : 0])
        if storage == .Stripped
        {
            addElement(ref setup, [0x42, 0x55], [0x0B, 0x77])
        }

        var compression, encoding: Array!{u8}
        addElement(ref compression, [0x50, 0x34], setup.toSlice())
        addElement(ref encoding, [0x62, 0x40], compression.toSlice())
        addElement(ref track, [0x6D, 0x80], encoding.toSlice())
    }

    var cluster: Array!{u8}
    addElement(ref cluster, [0xE7], [0])
    for index in native.packetCount()
    {
        let packet  = try native.packet(index)
        let payload = bytes.toSlice()[packet.sourceOffset until packet.sourceOffset + packet.byteSize]
        let time    = cast(u16, index * FrameMilliseconds + (index > 2 ? 500_u64 : 0))
        var block: Array!{u8}
        block.add([0x81_u8, cast(u8, time >> 8), cast(u8, time & 0xFF), 0x80])
        switch #complete storage
        {
        case .Plain:
            block.add(payload)

        case .Stripped:
            block.add(payload[2 to])

        case .Deflated:
            var codec: Compress.ZLib
            block.add((try codec.compress(payload)).toSlice())
        }

        addElement(ref cluster, [0xA3], block.toSlice())
    }

    return matroskaOf(track.toSlice(), cluster.toSlice())
}
