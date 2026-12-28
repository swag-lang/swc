//! Format: Joint Photographic Experts Group (JPEG) decoder component.
//! Supported: Sequential, progressive and lossless grayscale, YCbCr, RGB, and CMYK or YCCK images.
//! Not supported: Arithmetic-coded lossless and hierarchical JPEG, and unsupported chroma sampling layouts.
//! Role: This file owns Huffman table construction and entropy decoding.
//
#global namespace Jpg

using Core

// The Huffman tables of the specification, from ITU-T T.81 annex K.
//
// A stream may leave them out and rely on these instead — an abbreviated stream, which is what
// the Motion JPEG frames of a camera are. The counts carry a leading zero so that they are
// indexed by code length, from one to sixteen, the way both codecs read them.
const StdDcLuminanceNrCodes   = [0_u8, 0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0]
const StdDcLuminanceValues    = [0_u8, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
const StdDcChrominanceNrCodes = [0_u8, 0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0]
const StdDcChrominanceValues  = [0_u8, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11]
const StdAcLuminanceNrCodes   = [0_u8, 0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 0x7D]
const StdAcChrominanceNrCodes = [0_u8, 0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 0x77]

const StdAcLuminanceValues: [?] u8 = [
    0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, 0x13, 0x51, 0x61, 0x07,
    0x22, 0x71, 0x14, 0x32, 0x81, 0x91, 0xA1, 0x08, 0x23, 0x42, 0xB1, 0xC1, 0x15, 0x52, 0xD1, 0xF0,
    0x24, 0x33, 0x62, 0x72, 0x82, 0x09, 0x0A, 0x16, 0x17, 0x18, 0x19, 0x1A, 0x25, 0x26, 0x27, 0x28,
    0x29, 0x2A, 0x34, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3A, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49,
    0x4A, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5A, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69,
    0x6A, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7A, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89,
    0x8A, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9A, 0xA2, 0xA3, 0xA4, 0xA5, 0xA6, 0xA7,
    0xA8, 0xA9, 0xAA, 0xB2, 0xB3, 0xB4, 0xB5, 0xB6, 0xB7, 0xB8, 0xB9, 0xBA, 0xC2, 0xC3, 0xC4, 0xC5,
    0xC6, 0xC7, 0xC8, 0xC9, 0xCA, 0xD2, 0xD3, 0xD4, 0xD5, 0xD6, 0xD7, 0xD8, 0xD9, 0xDA, 0xE1, 0xE2,
    0xE3, 0xE4, 0xE5, 0xE6, 0xE7, 0xE8, 0xE9, 0xEA, 0xF1, 0xF2, 0xF3, 0xF4, 0xF5, 0xF6, 0xF7, 0xF8,
    0xF9, 0xFA]

const StdAcChrominanceValues: [?] u8 = [
    0x00, 0x01, 0x02, 0x03, 0x11, 0x04, 0x05, 0x21, 0x31, 0x06, 0x12, 0x41, 0x51, 0x07, 0x61, 0x71,
    0x13, 0x22, 0x32, 0x81, 0x08, 0x14, 0x42, 0x91, 0xA1, 0xB1, 0xC1, 0x09, 0x23, 0x33, 0x52, 0xF0,
    0x15, 0x62, 0x72, 0xD1, 0x0A, 0x16, 0x24, 0x34, 0xE1, 0x25, 0xF1, 0x17, 0x18, 0x19, 0x1A, 0x26,
    0x27, 0x28, 0x29, 0x2A, 0x35, 0x36, 0x37, 0x38, 0x39, 0x3A, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48,
    0x49, 0x4A, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59, 0x5A, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68,
    0x69, 0x6A, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7A, 0x82, 0x83, 0x84, 0x85, 0x86, 0x87,
    0x88, 0x89, 0x8A, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9A, 0xA2, 0xA3, 0xA4, 0xA5,
    0xA6, 0xA7, 0xA8, 0xA9, 0xAA, 0xB2, 0xB3, 0xB4, 0xB5, 0xB6, 0xB7, 0xB8, 0xB9, 0xBA, 0xC2, 0xC3,
    0xC4, 0xC5, 0xC6, 0xC7, 0xC8, 0xC9, 0xCA, 0xD2, 0xD3, 0xD4, 0xD5, 0xD6, 0xD7, 0xD8, 0xD9, 0xDA,
    0xE2, 0xE3, 0xE4, 0xE5, 0xE6, 0xE7, 0xE8, 0xE9, 0xEA, 0xF2, 0xF3, 0xF4, 0xF5, 0xF6, 0xF7, 0xF8,
    0xF9, 0xFA]

internal impl Decoder
{
    func compileHuffMap!{BITS: s32, PACK_AMPLITUDE: bool}(counts, symbols: [..] const u8)->struct { lookup: [1 << BITS] s32, tree: [512] s32 }
    {
        var result: #returntype
        buildHuffMap(counts.buffer, symbols.buffer, result.lookup, result.tree, BITS, PACK_AMPLITUDE)
        return result
    }

    const DcLuminanceMap   = #run compileHuffMap!{HuffLookupBits, false}(StdDcLuminanceNrCodes, StdDcLuminanceValues)
    const DcChrominanceMap = #run compileHuffMap!{HuffLookupBits, false}(StdDcChrominanceNrCodes, StdDcChrominanceValues)
    const AcLuminanceMap   = #run compileHuffMap!{BaselineAcLookupBits, true}(StdAcLuminanceNrCodes, StdAcLuminanceValues)
    const AcChrominanceMap = #run compileHuffMap!{BaselineAcLookupBits, true}(StdAcChrominanceNrCodes, StdAcChrominanceValues)

    func isStandardHuffMap(counts, symbols: [*] const u8, standardCounts, standardSymbols: [..] const u8)->bool
    {
        return Memory.compare(counts, standardCounts.buffer, standardCounts.count) == 0 and
               Memory.compare(symbols, standardSymbols.buffer, standardSymbols.count) == 0
    }

    func standardHuffMap(index: s32, counts, symbols: [*] const u8)->struct { lookup: maybe [..] const s32, tree: maybe [..] const s32 }
        where result from nothing
    {
        switch index
        {
        case 0:
            if isStandardHuffMap(counts, symbols, StdDcLuminanceNrCodes, StdDcLuminanceValues)
            {
                return {DcLuminanceMap.lookup, DcLuminanceMap.tree}
            }

        case 1:
            if isStandardHuffMap(counts, symbols, StdDcChrominanceNrCodes, StdDcChrominanceValues)
            {
                return {DcChrominanceMap.lookup, DcChrominanceMap.tree}
            }

        case MaxHuffTables / 2:
            if isStandardHuffMap(counts, symbols, StdAcLuminanceNrCodes, StdAcLuminanceValues)
            {
                return {AcLuminanceMap.lookup, AcLuminanceMap.tree}
            }

        case (MaxHuffTables / 2) + 1:
            if isStandardHuffMap(counts, symbols, StdAcChrominanceNrCodes, StdAcChrominanceValues)
            {
                return {AcChrominanceMap.lookup, AcChrominanceMap.tree}
            }
        }

        return {null, null}
    }

    // Reports whether the stream defined no Huffman table at all.
    //
    // That is the one case the standard tables may be substituted in. A stream defining some
    // tables and not the one a scan asks for is malformed, and filling the gap would decode it
    // to noise instead of reporting it.
    mtd const hasNoHuffTable()->bool
    {
        for i in MaxHuffTables where .huffNum[i].count
        {
            return false
        }

        return true
    }

    // Installs the Huffman tables of the specification, for a stream that defines none.
    //
    // A Motion JPEG frame written by a camera is an abbreviated stream: it carries the quantizer
    // it chose and expects the decoder to already know the entropy coding. Every such frame of a
    // recording would otherwise fail on its first scan.
    mtd installDefaultHuffTables()
    {
        .setHuffTable(0, StdDcLuminanceNrCodes, StdDcLuminanceValues)
        .setHuffTable(1, StdDcChrominanceNrCodes, StdDcChrominanceValues)
        .setHuffTable(MaxHuffTables >> 1, StdAcLuminanceNrCodes, StdAcLuminanceValues)
        .setHuffTable((MaxHuffTables >> 1) + 1, StdAcChrominanceNrCodes, StdAcChrominanceValues)
    }

    // Stores one table in the layout the scan reads: counts indexed by code length, then values.
    private mtd setHuffTable(index: s32, counts, values: [..] const u8)
    {
        .h[index].ready = false
        .huffNum[index].resize(17)
        .huffVal[index].resize(256)
        Memory.copy(.huffNum[index].storage(), counts.buffer, 17)
        Memory.copy(.huffVal[index].storage(), values.buffer, values.count)
    }
}
