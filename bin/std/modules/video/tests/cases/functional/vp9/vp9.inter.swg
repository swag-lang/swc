#global private

using Core

struct InterFixture
{
    name:     string
    pictures: u64
    digest:   string
}

// Libvpx decodes these clips to the same samples. The digest covers the displayed pictures in order.
#test
{
    const Fixtures = [
        InterFixture{"vp9-profile0-inter-odd.ivf", 21, "C60024FD7C74DDD1DE4EDA5C511226C6"},           // Subsample motion with each filter.
        InterFixture{"vp9-profile0-inter-compound.ivf", 30, "8979D9F866EC488D64336A86B2F5BE0A"},      // Hidden and averaged references.
        InterFixture{"vp9-profile0-inter-resize.ivf", 20, "4FC2B91A0997E3F526BF178EF683D6D4"},        // References of another size.
        InterFixture{"vp9-profile0-inter-multitile.ivf", 6, "B8C3B4385A2B7480D5B9C57D1139D0EB"},      // Two tile rows and columns.
        InterFixture{"vp9-profile0-inter-segmented.ivf", 21, "BEBA83E30DB9CDBB80D801176DB4077D"},     // Predicted segment maps.
        InterFixture{"vp9-profile1-inter-422.ivf", 8, "E9C1EF53D0451F4A8871C765E1C20C5B"},
        InterFixture{"vp9-profile1-inter-440.ivf", 8, "898BE0C6F82200E439BE2BF4EC6B8573"},
        InterFixture{"vp9-profile1-inter-444.ivf", 8, "F6EA24D90FDBA056483046A756FEAB6E"},
        InterFixture{"vp9-profile2-inter-10.ivf", 8, "0596E3B36634E15E9411EC86B50AD196"},
        InterFixture{"vp9-profile2-inter-12.ivf", 8, "6E898E88F867929211DC5C017CBCFB2D"},
        InterFixture{"vp9-profile3-inter-422-10.ivf", 8, "36D45AC45506089F0B31837C4DC0F145"},
        InterFixture{"vp9-profile3-inter-440-10.ivf", 8, "26A11044119228410DAAA7B51988C1AC"},
        InterFixture{"vp9-profile3-inter-444-12.ivf", 8, "AF2E7F349D88BB952A12203CA2765962"},
        InterFixture{"vp9-profile3-inter-resize.ivf", 10, "A13D0EE2826FE2AA0228A12574A8EAE1"}]     // 4:2:2 references of another size.
    for fixture in Fixtures
    {
        let source = expect File.readAllBytes(videoFixturePath(fixture.name))
        var decoder:     Vp9.Decoder
        var visible:     Array!{u8}
        var pictures:    u64
        var packetIndex: u64
        while pictures < fixture.pictures
        {
            let packet = expect ivfPacket(source.toSlice(), packetIndex)
            let index  = expect Vp9.indexPacket(packet)
            var offset: u64
            for frame in index.frameCount
            {
                let end     = offset + index.frameSizes[frame]
                let picture = expect decoder.decodeFrame(packet[offset until end])
                if picture
                {
                    pictures += 1
                    visible.add(packedVp9Frame(picture.frame()).toSlice())
                }

                offset = end
            }

            packetIndex += 1
        }

        Swag.require(pictures == fixture.pictures)
        Swag.require(Hash.Md5.toString(Hash.Md5.compute(visible.toSlice())) == fixture.digest, fixture.name)
    }
}

// A picture beyond the supported area is refused before any surface is allocated.
#test
{
    let source = expect File.readAllBytes(videoFixturePath("vp9-profile0.ivf"))
    var packet: Array!{u8}
    packet.add(expect ivfPacket(source.toSlice(), 0))

    // The two sixteen-bit dimensions start in the middle of the fifth byte.
    packet[4] |= 0x0F
    for index in 5_u64 until 8
    {
        packet[index] = 0xFF
    }

    packet[8] |= 0xF0
    var outcome: Swag.Error
    discard catch decodeVp9Picture(packet.toSlice()) into outcome
    Swag.require(outcome.value() is Errors.UnsupportedFormatError)
}
