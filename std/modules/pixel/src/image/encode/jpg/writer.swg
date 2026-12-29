//! Format: Joint Photographic Experts Group (JPEG) encoder component.
//! Supported: Sequential and progressive Huffman-coded output from 8-bit RGB/BGR and grayscale images.
//! Not supported: Arithmetic, lossless, CMYK/YCCK, and alpha output.
//! Role: This file owns JPEG bitstream and marker emission.
//
#global namespace Jpg
#global #[Swag.StrictSafety]

using Core, Core.Errors

impl Writer
{
    #[Swag.Inline]
    mtd writeByte(b: u8)
        where ends .stream
    {
        .outBuf[.outCount] = b
        .outCount += 1
        if .outCount == OutBufSize
        {
            .flushStaged()
        }
    }

    #[Swag.Inline]
    mtd writeWord(w: u16)
        where ends .stream
    {
        .writeByte(cast(u8, (w >> 8)))
        .writeByte(cast(u8, (w & 0xFF)))
    }

    mtd writeBytes(s: [..] const u8)
        where ends .stream
    {
        // Everything the encoder emits goes through the staging buffer, so a bulk segment has to
        // hand over what is already staged before appending itself.
        .flushStaged()
        .stream.addBytes(s)
    }

    // Hands the staged bytes to the output buffer. Call it once the stream is complete.
    mtd flushStaged()
        where ends .stream
    {
        if not .outCount
        {
            return
        }

        .stream.addBytes(.outBuf[until .outCount])
        .outCount = 0
    }

    // Split a code at the word boundary and carry its unwritten suffix into the next word.
    #[Swag.Inline]
    mtd writePackedCode!{Raw: bool = false}(code: u32)
        where ends .stream
    {
        .appendEntropyBits!{Raw}(code >> PackedLengthShift, code & PackedBitsMask)
    }

    #[Swag.Inline]
    func withAmplitude(code: u32, value: s32, category: u8)->u32
    {
        let mask      = (1_u32 << category) - 1
        let amplitude = cast #bit(u32, (value + (value >> 31))) & mask
        return code | amplitude
    }

    #[Swag.Inline]
    mtd appendEntropyBits!{Raw: bool = false}(length: u32, bits: u32)
        where ends .stream
    {
        let total = .bitCount + length
        if total < 64
        {
            .bitBuffer = (.bitBuffer << length) | bits
            .bitCount  = total
        }
        else
        {
            let remaining = total - 64
            let word      = (.bitBuffer << (64 - .bitCount)) | (cast(u64, bits) >> remaining)
            .bitBuffer = bits
            .bitCount  = remaining
            #static if Raw
            {
                .writeRawEntropyWord(word)
            }
            else
            {
                .writeEntropyWord(word)
            }
        }
    }

    #[Swag.Inline]
    private mtd writeEntropyByte(byte: u8)
    {
        .writeByte(byte)
        if byte == 0xFF
        {
            .writeByte(0)
        }
    }

    #[Swag.Inline]
    private func containsEntropyMarker(word: u64)->bool
    {
        let low = word & 0x7F7F_7F7F_7F7F_7F7F_u64
        return ((low + 0x0101_0101_0101_0101_u64) & word & 0x8080_8080_8080_8080_u64) != 0
    }

    #[Swag.Inline]
    private mtd stageEntropyWord(word: u64)
    {
        Slice.storeAt(.outBuf, .outCount, Math.nativeToBigEndian(word))
        .outCount += 8
        if .outCount == OutBufSize
        {
            .flushStaged()
        }
    }

    #[Swag.NoInline]
    private mtd writeEntropyWord(word: u64)
    {
        if not containsEntropyMarker(word) and .outCount <= OutBufSize - 8
        {
            .stageEntropyWord(word)
        }
        else
        {
            for byteIndex in 8
            {
                .writeEntropyByte(cast(u8, (word >> (56 - byteIndex * 8)) & 0xFF))
            }
        }
    }

    #[Swag.NoInline]
    private mtd writeRawEntropyWord(word: u64)
    {
        // Each worker emits complete words until its final byte flush.
        .stageEntropyWord(word)
    }

    #[Swag.Inline]
    private mtd joinEntropyWord(word: u64)
    {
        if .outCount <= OutBufSize - 8 and not containsEntropyMarker(word)
        {
            .stageEntropyWord(word)
        }
        else
        {
            .writeEntropyWord(word)
        }
    }

    // The accumulator carries a fixed alignment through every full raw word.
    mtd appendRawEntropy(bytes: [..] const u8)
        where ends .stream
    {
        let words     = bytes.count / 8
        let alignment = .bitCount
        if alignment == 0
        {
            for index in words
            {
                .joinEntropyWord(Math.bigEndianToNative(Slice.loadAt!{u64}(bytes, index * 8)))
            }
        }
        else
        {
            let highShift = 64 - alignment
            var pending   = .bitBuffer
            for index in words
            {
                let word = Math.bigEndianToNative(Slice.loadAt!{u64}(bytes, index * 8))
                .joinEntropyWord((pending << highShift) | (word >> alignment))
                pending = word
            }

            .bitBuffer = pending
        }

        for byte in bytes[words * 8 to]
        {
            .appendEntropyBits(8, byte)
        }
    }

    mtd flushEntropyBytes!{Raw: bool = false}()
        where ends .stream
    {
        while .bitCount >= 8
        {
            .bitCount -= 8
            let byte = cast(u8, ((.bitBuffer >> .bitCount) & 0xFF))
            #static if Raw
            {
                .writeByte(byte)
            }
            else
            {
                .writeEntropyByte(byte)
            }
        }
    }

    mtd writeMetadata(image: *const Image) fail
        where ends .stream
    {
        for ref md in image.metadata
        {
            if .writesOwnRecord(md)
            {
                continue
            }

            if md.signature > 15
            {
                fail UnsupportedFormatError{"JPEG metadata signatures must be from 0 through 15"}
            }

            for c in md.tag where c == 0
            {
                fail UnsupportedFormatError{"JPEG metadata tags cannot contain NUL"}
            }

            if md.tag.count > 65_532
            {
                fail UnsupportedFormatError{"JPEG metadata tag and value exceed the segment size limit"}
            }

            if md.value.count > 65_532 - md.tag.count
            {
                fail UnsupportedFormatError{"JPEG metadata tag and value exceed the segment size limit"}
            }
        }

        try .writeJfif(image)
        for ref md in image.metadata
        {
            if not .writesOwnRecord(md)
            {
                .writeRecord(md.signature, md.tag.toSlice(), md.value.toSlice())
                continue
            }

            if Metadata.isXmp(md)
            {
                // A packet that needs several segments is left out, like by most writers.
                if md.value.count <= 65_532 - Metadata.JpegXmpTag.count
                {
                    .writeRecord(1, cast([..] const u8, Metadata.JpegXmpTag), md.value.toSlice())
                }
            }
            else if md.signature == 1
            {
                // The identifier ends with two zeros, whichever format the record comes from.
                let block = Exif.blockOf(md)
                .writeWord(0xFFE1)
                .writeWord(cast(u16, 8 + block.count))
                .writeBytes(cast([..] const u8, "Exif"))
                .writeWord(0)
                .writeBytes(block)
            }
            else if isProfile(md)
            {
                const PartBytes = 65_000_u64
                let bytes = md.value.toSlice()
                let parts = (bytes.count + PartBytes - 1) / PartBytes
                for i in parts
                {
                    var segment: Array!{u8}
                    segment.add([cast(u8, i + 1), cast(u8, parts)])
                    segment.add(bytes[i * PartBytes until Math.min((i + 1) * PartBytes, bytes.count)])
                    .writeRecord(2, cast([..] const u8, "ICC_PROFILE"), segment.toSlice())
                }
            }
            else if isComment(md)
            {
                .writeWord(0xFFFE)
                .writeWord(cast(u16, 2 + md.value.count))
                .writeBytes(md.value.toSlice())
            }
        }
    }

    mtd writeRecord(segment: u32, tag, value: [..] const u8)
        where ends .stream
    {
        .writeWord(0xFFE0_u16 + cast(u16, segment))
        .writeWord(3 + cast(u16, tag.count) + cast(u16, value.count))
        .writeBytes(tag)
        .writeByte(0)
        .writeBytes(value)
    }

    // Other formats keep the profile in one piece, and JPEG numbers up to 255 segments.
    func isProfile(record: *const ImageMetadata)->bool =>
        record.signature == 0 and
        record.isTag("ICC") and
        record.value.count and
        record.value.count <= 255 * 65_000

    func isComment(record: *const ImageMetadata)->bool =>
        record.signature == 0 and record.isTag("Comment") and record.value.count <= 65_533

    // Tells the records that JPEG stores in its own way from the ones that it keeps as they are.
    func writesOwnRecord(record: *const ImageMetadata)->bool
    {
        let isExif = record.signature == 1 and
                     record.isTag("Exif") and
                     Exif.blockOf(record).count <= 65_527 and
                     Exif.blockOf(record).count != 0
        return isExif or
               isProfile(record) or
               isComment(record) or
               Metadata.isXmp(record) or
               Metadata.isJfif(record) or
               Metadata.isDensityRecord(record)
    }

    // The JFIF header comes first. A picture without density from another format needs none.
    mtd writeJfif(image: *const Image) fail
        where ends .stream
    {
        var density: Metadata.Density
        for ref md in image.metadata where Metadata.isDensityRecord(md)
        {
            density = Metadata.densityOf(Slice.ofValue(md))
        }

        for ref md in image.metadata where Metadata.isJfif(md)
        {
            var value = md.value
            if value[2] == 0 and density.isKnown()
            {
                Metadata.writeJfifDensity(value.toSlice()[2 until 7], density)
            }

            .writeRecord(0, md.tag.toSlice(), value.toSlice())
            return
        }

        if density.isKnown()
        {
            var value: [9] u8 = [1, 1, 1, 0, 0, 0, 0, 0, 0]     // Version 1.1, without a preview.
            Metadata.writeJfifDensity(value[2 until 7], density)
            .writeRecord(0, cast([..] const u8, "JFIF"), value)
        }
    }

    mtd writeDQTinfo()
        where ends .stream
    {
        .writeWord(.dqtInfo.marker)
        .writeWord(.dqtInfo.length)
        .writeByte(.dqtInfo.infoQty)
        .writeBytes(.dqtInfo.tableY)
        .writeByte(.dqtInfo.infoQtcb)
        .writeBytes(.dqtInfo.tableCb)
    }

    mtd writeFrameHeader(image: *const Image, progressive, grayscale: bool, lumaSampling: u8)
        where ends .stream
    {
        .writeWord(progressive ? 0xFFC2_u16 : SOF0info.marker)
        .writeWord(grayscale ? 11_u16 : SOF0info.length)
        .writeByte(SOF0info.precision)
        .writeWord(cast(u16, image.height))
        .writeWord(cast(u16, image.width))
        .writeByte(grayscale ? 1_u8 : SOF0info.numComponents)
        .writeByte(SOF0info.idy)
        .writeByte(grayscale ? 0x11_u8 : lumaSampling)
        .writeByte(SOF0info.qty)
        if grayscale
        {
            return
        }

        .writeByte(SOF0info.idcb)
        .writeByte(SOF0info.hvcb)
        .writeByte(SOF0info.qtcb)
        .writeByte(SOF0info.idcr)
        .writeByte(SOF0info.hvcr)
        .writeByte(SOF0info.qtcr)
    }

    mtd writeDHTinfo()
        where ends .stream
    {
        .writeWord(.dhtInfo.marker)
        .writeWord(.dhtInfo.length)
        .writeByte(.dhtInfo.infoHTYDC)
        .writeBytes(.dhtInfo.nrcodesYDC)
        .writeBytes(.dhtInfo.valuesYDC)
        .writeByte(.dhtInfo.infoHTYAC)
        .writeBytes(.dhtInfo.nrcodesYAC)
        .writeBytes(.dhtInfo.valuesYAC)
        .writeByte(.dhtInfo.infoHTCbDC)
        .writeBytes(.dhtInfo.nrcodesCbDC)
        .writeBytes(.dhtInfo.valuesCbDC)
        .writeByte(.dhtInfo.infoHTCbAC)
        .writeBytes(.dhtInfo.nrcodesCbAC)
        .writeBytes(.dhtInfo.valuesCbAC)
    }

    mtd writeSingleScanHeader(component, tables, first, last: u8)
        where ends .stream
    {
        .writeWord(SOSinfo.marker)
        .writeWord(8)
        .writeByte(1)
        .writeByte(component)
        .writeByte(tables)
        .writeByte(first)
        .writeByte(last)
        .writeByte(0)     // Send all coefficient bits in this scan.
    }

    mtd writeProgressiveDcHeader(grayscale: bool)
        where ends .stream
    {
        if grayscale
        {
            .writeSingleScanHeader(1, 0, 0, 0)
            return
        }

        .writeWord(SOSinfo.marker)
        .writeWord(SOSinfo.length)
        .writeByte(SOSinfo.numComponents)
        .writeByte(SOSinfo.idy)
        .writeByte(0x00)
        .writeByte(SOSinfo.idcb)
        .writeByte(0x10)
        .writeByte(SOSinfo.idcr)
        .writeByte(0x10)
        .writeByte(0)     // DC only.
        .writeByte(0)
        .writeByte(0)     // Send all coefficient bits in this scan.
    }

    mtd writeSOSinfo()
        where ends .stream
    {
        .writeWord(SOSinfo.marker)
        .writeWord(SOSinfo.length)
        .writeByte(SOSinfo.numComponents)
        .writeByte(SOSinfo.idy)
        .writeByte(SOSinfo.hty)
        .writeByte(SOSinfo.idcb)
        .writeByte(SOSinfo.htcb)
        .writeByte(SOSinfo.idcr)
        .writeByte(SOSinfo.htcr)
        .writeByte(SOSinfo.ss)
        .writeByte(SOSinfo.se)
        .writeByte(SOSinfo.bf)
    }
}
