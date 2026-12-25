#global private

using Core, Core.Errors

// The NAL unit types and SEI payload type that carry decoded picture digests.
const PrefixSeiNal = 39_u32
const SuffixSeiNal = 40_u32
const DecodedPictureHashPayload = 132_u32

// Decodes an elementary H.265 byte stream and checks every picture against the digest the stream
// carries for it.
//
// A conformance bitstream states the digest of each decoded picture in a supplemental enhancement
// information message, so the stream is its own reference: a picture that reconstructs to anything
// other than what the standard says produces a different digest, and the first picture that does
// says where the decoder went wrong. Nothing here trusts this module's own encoders.
struct ConformanceRun
{
    decoder:      Hevc.Decoder
    expected:     Array!{String}
    produced:     Array!{String}
    pictureCount: u32
    hashCount:    u32
}

impl ConformanceRun
{
    // Runs one Annex B byte stream through the decoder.
    mtd run(path: string) fail
    {
        // Whether a wavefront picture is decoded row by row or one row per worker is read from
        // the pool, so this file run on its own would never reach the concurrent path.
        let savedWorkers = Swag.workerCount()
        defer Swag.setWorkerCount(savedWorkers)
        Swag.setWorkerCount(16)

        let bytes = try File.readAllBytes(path)
        let data  = bytes.toSlice()

        // Annex B frames every unit with a three or four byte start code.
        var starts: Array!{u64}
        var index = 0_u64
        while index + 3 <= data.count
        {
            if data[index] == 0 and data[index + 1] == 0 and data[index + 2] == 1
            {
                starts.add(index + 3)
                index += 3
                continue
            }

            index += 1
        }

        for entry in starts.count
        {
            let first = starts[entry]
            var last  = entry + 1 < starts.count ? starts[entry + 1] - 3 : data.count

            // A start code may carry a leading zero byte that belongs to neither unit.
            while last > first and data[last - 1] == 0
            {
                last -= 1
            }

            if last <= first
            {
                continue
            }

            let unit    = data[first until last]
            let nalType = cast(u32, (unit[0] >> 1)) & 0x3F
            if nalType == PrefixSeiNal or nalType == SuffixSeiNal
            {
                .readHashMessages(unit)
                continue
            }

            let started = try .decoder.readNalUnit(unit)
            if started and .decoder.finishedFrame
            {
                .recordPicture(.decoder.finishedFrame)
                .decoder.finishedFrame = null
            }
        }

        let last = try .decoder.finishPicture()
        if last
        {
            .recordPicture(last)
        }
    }

    // Reads the decoded picture digests out of one supplemental enhancement information unit.
    private mtd readHashMessages(unit: [..] const u8)
    {
        var payload: Array!{u8}
        unescapeRbsp(ref payload, unit[2 until unit.count])
        let bytes = payload.toSlice()

        var offset = 0_u64
        while offset + 2 < bytes.count
        {
            var payloadType = 0_u32
            while offset < bytes.count and bytes[offset] == 0xFF
            {
                payloadType += 255
                offset      += 1
            }

            if offset >= bytes.count
            {
                return
            }

            payloadType += cast(u32, bytes[offset])
            offset      += 1

            var payloadSize = 0_u64
            while offset < bytes.count and bytes[offset] == 0xFF
            {
                payloadSize += 255
                offset      += 1
            }

            if offset >= bytes.count
            {
                return
            }

            payloadSize += cast(u64, bytes[offset])
            offset      += 1

            if offset + payloadSize > bytes.count
            {
                return
            }

            if payloadType == DecodedPictureHashPayload and payloadSize > 0
            {
                .readPictureHash(bytes[offset until offset + payloadSize])
            }

            offset += payloadSize
        }
    }

    // Reads one `decoded_picture_hash` message, clause D.2.19.
    private mtd readPictureHash(payload: [..] const u8)
    {
        // Only the message digest form is read; the two checksum forms would need their own
        // implementations and no stream this suite carries uses them.
        if payload[0] != 0
        {
            return
        }

        var text: String
        for index in 1 until payload.count
        {
            appendHexByte(ref text, payload[index])
        }

        .expected.add(#move text)
        .hashCount += 1
    }

    // Computes the digest of one decoded picture the way clause D.3.19 states it.
    private mtd recordPicture(frame: *Hevc.Frame)
    {
        // The harness shows every picture immediately, so the buffer may reuse it at once.
        frame.outputNeeded = false
        .pictureCount      += 1

        let sps = .decoder.activeSps
        if not sps
        {
            return
        }

        var text: String
        for component in sps.chromaArrayType ? 3_u32 : 1_u32
        {
            let bitDepth = component == 0 ? sps.bitDepthLuma : sps.bitDepthChroma
            let width    = component == 0 ? sps.width : sps.width / sps.subWidthC
            let height   = component == 0 ? sps.height : sps.height / sps.subHeightC
            let stride   = component == 0 ? frame.strideLuma : frame.strideChroma
            let plane    = component == 0 ? frame.luma.storage() : (component == 1 ? frame.chromaB.storage() : frame.chromaR.storage())
            let origin   = cast(u64, Hevc.FramePadding) * stride + cast(u64, Hevc.FramePadding)

            var digest: Hash.Md5
            digest.reset()

            // A sample wider than eight bits contributes two bytes, least significant first.
            var row: Array!{u8}
            row.resize(cast(u64, width) * (bitDepth > 8 ? 2 : 1))
            let output = row.storage()

            for y in height
            {
                let line = origin + cast(u64, y) * stride
                if bitDepth > 8
                {
                    for x in width
                    {
                        let value = plane[line + cast(u64, x)]
                        output[cast(u64, x) * 2]     = cast(u8, (value & 0xFF))
                        output[cast(u64, x) * 2 + 1] = cast(u8, (value >> 8))
                    }
                }
                else
                {
                    for x in width
                    {
                        output[x] = cast(u8, plane[line + cast(u64, x)])
                    }
                }

                digest.update(row.toSlice())
            }

            text.append(Hash.Md5.toString(digest.finalize()))
        }

        .produced.add(#move text)
    }

    // Returns the first picture whose digest differs, or minus one when they all agree.
    mtd const firstMismatch()->s32
    {
        let count = Math.min(.expected.count, .produced.count)
        for index in count
        {
            if .expected[index] != .produced[index]
            {
                return cast(s32, index)
            }
        }

        return -1
    }
}

// Appends one byte as two uppercase hexadecimal digits.
func appendHexByte(text: *String, value: u8)
{
    const Digits = "0123456789ABCDEF"
    text.append(Digits[cast(u64, (value >> 4))])
    text.append(Digits[cast(u64, (value & 15))])
}

// Decodes one conformance bitstream and requires every picture to match its own digest.
func checkConformance(name: string, pictures: u32)
{
    var run: ConformanceRun
    expect run.run(videoFixturePath(name).toString())

    Swag.require(run.pictureCount == pictures)
    Swag.require(run.hashCount == pictures)
    Swag.require(run.firstMismatch() < 0)
}

// Every intra prediction mode, at every transform size, in an intra-only stream.
#test
{
    checkConformance("hevc-ipred-a-docomo-2.bit", 20)
}

// Merge candidate derivation at every permitted candidate count.
#test
{
    checkConformance("hevc-merge-a-ti-3.bit", 8)
}

// Temporal motion vector prediction, which reads the motion a reference picture exported.
#test
{
    checkConformance("hevc-tmvp-a-ms-3.bit", 17)
}

// Sample adaptive offset with random merge decisions, over intra and predicted pictures.
#test
{
    checkConformance("hevc-sao-a-mediatek-4.bit", 60)
}

// Ten-bit samples decoded through wavefront parallel processing, with independent and dependent
// slice segments and a quantization parameter that moves inside every transform unit. This is the
// combination a modern encoder produces, and the one the entropy synchronization has to survive.
#test
{
    checkConformance("hevc-wpp-a-ericsson-main10-2.bit", 48)
}

// PCM coding units of 8x8 to 32x32 samples between arithmetic-coded ones.
#test
{
    checkConformance("hevc-ipcm-a-nec-3.bit", 1)
}

// PCM coding units whose stored depth is lower than the picture depth.
#test
{
    checkConformance("hevc-ipcm-b-nec-3.bit", 1)
}

// Wavefront rows with two slices in each row.
#test
{
    checkConformance("hevc-wpp-d-ericsson-main-2.bit", 48)
}

// Wavefront rows where slices and dependent segments both end mid-row.
#test
{
    checkConformance("hevc-wpp-f-ericsson-main-2.bit", 48)
}

// A video parameter set identifier other than zero.
#test
{
    checkConformance("hevc-vpsid-a-vidyo-2.bit", 33)
}

// Parameter sets carrying every optional field.
#test
{
    checkConformance("hevc-ps-a-vidyo-3.bit", 25)
}

// Transform-skip blocks, with sign hiding and large coefficients.
#test
{
    checkConformance("hevc-tskip-a-ms-3.bit", 17)
}

// An IDR picture that discards the pictures not yet shown.
#test
{
    checkConformance("hevc-nooutprior-a-qualcomm-1.bit", 50)
}

// Picture parameter sets that change between pictures, with their own chroma quantizer offsets.
#test
{
    checkConformance("hevc-pps-a-qualcomm-7.bit", 81)
}

// Missing reference pictures, and a picture parameter set sent before its sequence.
#test
{
    checkConformance("hevc-rps-c-ericsson-5.bit", 40)
}

// The 4:4:4 range extensions: cross-component prediction, residual DPCM, persistent Rice adaptation.
#test
{
    checkConformance("hevc-wpp-high-tp-444-8bit-rext-apple-2.bit", 3)
}

// Intra 4:2:2 chroma angle adjustment, ten bits.
#test
{
    checkConformance("hevc-adjust-ipred-angle-a-rext-mitsubishi-1.bit", 3)
}

// Scaling lists over 4:4:4 transforms, 32x32 chroma included.
#test
{
    checkConformance("hevc-qmatrix-a-rext-sony-1.bit", 20)
}

// Luma of ten bits beside chroma of nine.
#test
{
    checkConformance("hevc-tsuneqbd-a-main10-technicolor-2.bit", 8)
}

// Extension data and flags a decoder has to skip.
#test
{
    checkConformance("hevc-ext-a-ericsson-4.bit", 3)
}

// Units that bypass the transform and the quantizer, between units that are filtered. Neither
// loop filter may touch a lossless sample.
#test
{
    checkConformance("x265-cu-lossless.hevc", 8)
}

// Sixteen-bit monochrome samples in every stage of an intra picture.
#test
{
    checkConformance("hevc-general-16b-400-rext-sony-1-start.bit", 1)
}

// Extended precision: coefficients past sixteen bits, and the binarization that limits them.
#test
{
    checkConformance("hevc-extprec-main-444-16-intra-8bit-rext-sony-1-end.bit", 1)
}

// Sixteen-bit 4:4:4 samples in wavefront rows that restart with each tile.
#test
{
    checkConformance("hevc-wavetiles-rext-sony-2-start.bit", 1)
}

// Extended precision in predicted pictures, with wavefront rows inside tiles.
#test
{
    checkConformance("hevc-wpp-and-tile-ext-prec-rext-apple-2.bit", 3)
}
