#global #[Swag.StrictSafety]

#global private

using Swag, Core, Core.Errors

const CodingMarker: [2] u8 = [0xFF, 0x52]
const Overlong:     [2] u8 = [0xFF, 0xFF]

struct BlockShape
{
    width, height, bitPlanes, magnitudeBits, passes: u32
    verticalCausal: bool
}

struct BlockCase
{
    shape: BlockShape
    cleanup, refinement, expected: string
}

// OpenJPH wrote the cleanup passes. The refinement passes are arbitrary bytes, which any decoder must
// read the same way. The expected coefficients come from the OpenJPH decoder.
const Blocks: [4] BlockCase = [
    {{8, 7, 2, 27, 2, false},
     "gN6xknIVUzbRYEj+v0fHUscHN2uOdnzM0QE=",
     "i/8moP9//wkJw3/oRhv/fyNy/3//f83/f/9hc39/YvX/f5//bx1//yNY",
     "BgAAAA4AAAADAAAA+v////b////2////9v///wYAAAAGAAAAAwAAAAoAAAD6////CgAAAP3///8KAAAA9v////r////y////AAAAAAAAAAAKAAAACgAAAPb////2////+v///woAAAD9////BgAAAP3///8OAAAA/f///woAAAAKAAAADgAAAPr///8KAAAAAwAAAAAAAAD6////9v///woAAAAKAAAACgAAAA4AAAD6////AAAAAAMAAAAOAAAA+v///wMAAAD9////CgAAAAYAAADy////+v///wAAAAA="},
    {{7, 7, 3, 5, 2, true},
     "rlrZQKIqUPNzvX2FJ+wA",
     "/ySY/1h/6S/2NtRQQShzf2D/Jo7/Jf8MCrD/bn//DHZ/+I77yv9/lahxDjPO/zLscP8QDEv/f3/nVH6AELf/fzv0nEWl/DX/f4rmAB2m/3j/f7ZTgUFukP9//3xs3P81f2b/f3X/HWsFUOutc/9/dn9YI54uY/9/wUb/GX+9iP9or4/K8v1/xv8N/380/39//3H/TVP/f/83nCh//xkBf/9/TnGO/3+zf/8PzXn/RviPPf9/bPn/f/89Av9cf/9/i3+S",
     "+v///wwAAAD0////DAAAAAwAAAAAAAAABgAAAAYAAAD0////9P////T///8AAAAAAAAAAPT///8MAAAABgAAAAwAAAAGAAAA9P////T///8MAAAA9P////r///8GAAAA+v///wAAAAAGAAAA9P////r///8GAAAADAAAAAwAAAD0////DAAAAPT///8MAAAA9P///wYAAAD6////9P///wAAAAD6////+v///wYAAAD6////9P////T////6////+v///w=="},
    {{5, 9, 2, 8, 3, true},
     "FFUVAGFkNAGpAL5Pi1Pm9/SL03VdvgA=",
     "/xj/N6xinf9N/waASH9/FuXUf/8E/28Kf3//RWH/DwxF/3//f/8EYP8e/380aUT+IX+L3G/Qx35gf47+Unh9KNT/ELT/Dn//Pyd//38JR/9//zTzav9/SsuXaVUZXf9/6/9/K/9//xP/f8pcV39Yf/9/DB/cC9ed8GmclFx0Fdal/1V//zf/f3/w/0Q+7f9/arJ/3qdUG+jC4tf/SUQlf5H/UDKc/39BtVz/Lf5g6a5//3//f6n/f/9dbH841wJ/4zRkZw4ML+/lo4z/fxhC/2LgjT+Q",
     "BQAAAPn////5/////f////3///8FAAAABQAAAAcAAAAHAAAACQAAAPP////7////4f////3///8NAAAA+/////n///8LAAAABwAAAA8AAAADAAAA6////wAAAAAJAAAADwAAAAUAAAANAAAA+f///+f///8DAAAA8f///wMAAAAFAAAA6////wMAAAD1////CQAAAAUAAADx////BwAAAP3////9/////f////3////9////"},
    {{5, 11, 2, 12, 3, false},
     "6X8/WBAYJcCQbXRLXEU1DBSTTis5+AELZ7/r6f5eTi9WdD5dQprcXNQB",
     "nX/y/yp7XPZOf/9k3h3/ItAvk77/fx9y/yr/In92xrYAQtapocjPCJ7/DfL/f5wMzgmr/38Gdb29z5Er/3//f/9O/0qk/3xYrFZ//38DO3//f4gFAH//f6ww/38FFkNE/yYMB61/3H//f/9//wKcrFr/X0T/NsPC/G16Ov9/J393Bv8ELn9//zwZ/0P/f78u/2D/f38zf7sAxZ28oP8TfxM0/wsV6g==",
     "6////7/////9/////f////n////d/////f///+H////t////+////wMAAAAHAAAA8f///wAAAAAHAAAAAAAAAA0AAAAnAAAA+/////3///9RAAAA+f///1UAAADh////BwAAABkAAAA1AAAAcQAAAAMAAADx////z////9n////9////WwAAABcAAADx////5/////P////h////9f///xcAAAD5////AAAAAAMAAAAbAAAADQAAAOf///8bAAAAAAAAANX///+j////8f///8v////3////HQAAAA=="}]

func checkBlock!{T}(block: *const Jp2Tier1.HtBlock, expected: [..] const u8)
{
    let samples = cast(u64, block.width) * block.height
    var output: [64] T
    expect Jp2Tier1.decodeHtBlock!{T}(output[until samples], block)
    Swag.require(expected.count == samples * 4)
    for index in samples
    {
        Swag.require(output[index] == Math.readLittleEndian!{s32}(expected, index * #sizeof(s32)))
    }
}

#test
{
    for ref entry in Blocks
    {
        let cleanup    = expect Base64.decode(entry.cleanup)
        let refinement = expect Base64.decode(entry.refinement)
        let expected   = expect Base64.decode(entry.expected)
        let shape      = entry.shape
        var block: Jp2Tier1.HtBlock = {
            shape.width, shape.height, shape.bitPlanes, shape.magnitudeBits, shape.passes, shape.verticalCausal,
            cleanup.toSlice(), refinement.toSlice()}
        checkBlock!{s32}(ref block, expected.toSlice())
        checkBlock!{s64}(ref block, expected.toSlice())

        // The last two bytes locate the streams, and the magnitudes stay below the subband's.
        var output: [64] s32
        let coefficients = output[until cast(u64, shape.width) * shape.height]
        block.cleanup = cleanup.toSlice()[until 1]
        requireError(try Jp2Tier1.decodeHtBlock!{s32}(coefficients, ref block), InvalidFormatError)
        block.cleanup = Overlong
        requireError(try Jp2Tier1.decodeHtBlock!{s32}(coefficients, ref block), InvalidFormatError)
        block.cleanup = cleanup.toSlice()
        if not shape.verticalCausal and shape.passes == 3
        {
            block.magnitudeBits = block.bitPlanes
            requireError(try Jp2Tier1.decodeHtBlock!{s32}(coefficients, ref block), InvalidFormatError)
        }

        block.magnitudeBits = 31
        requireError(try Jp2Tier1.decodeHtBlock!{s32}(coefficients, ref block), UnsupportedFormatError)
    }
}

func highThroughputSample(x, y, channel: u64)->s32
{
    return cast(s32, ((x * (channel + 2) + y * 3) & 127) + (x / 9 + y / 7) % 3 * 60)
}

func assertHighThroughputImage(image: Image, tolerance: s32)
{
    assertImage(image, 90, 61, .RGB8)
    for y in 61_u64
    {
        for x in 90_u64
        {
            for channel in 3_u64
            {
                let actual = cast(s32, image.pixels[((60 - y) * 90 + x) * 3 + channel])
                Swag.require(Math.abs(actual - highThroughputSample(x, y, channel)) <= tolerance)
            }
        }
    }
}

// The codestream has offset tiles and 5/3 wavelets. The JPH container holds 9/7 wavelets.
#test
{
    assertHighThroughputImage(expect Image.load(getTestFixturePath("jp2-ht-tiles.j2c")), 0)
    let path = getTestFixturePath("jp2-ht-lossy.jph")
    assertHighThroughputImage(expect Image.load(path), 3)
    let preview = expect Jp2.loadPreview(path, 45)
    assertImage(preview, 45, 31, .RGB8)

    // The other coding modes of a block do not apply to high-throughput coding.
    var bytes = expect File.readAllBytes(getTestFixturePath("jp2-ht-tiles.j2c"))
    let style = Slice.findSubslice(bytes.toSlice(), CodingMarker) + 12
    Swag.require(bytes[style] == 0x40)
    for mode in [0x80_u8, 0xC1, 0x41, 0x42, 0x44, 0x60]
    {
        bytes[style] = mode
        requireError(try Image.decode("mode.j2c", bytes.toSlice()), UnsupportedFormatError)
    }
}

// OpenJPH and OpenJPEG coded the blocks of these streams, which hold a ramp of eight rows.
const CleanupPasses = "/0//UQApQAAAAAAIAAAACAAAAAAAAAAAAAAACAAAAAgAAAAAAAAAAAABBwEB/1AACAACAAAAAv9SAAwAAAACAAAEBEAB/1wABCA4/5AACgAAAAAAngAB/5PDt+BrsxtE83DenFq/xtN4XEICAc6UZpuEERKCPKvolhGmpvEAzsxtbbogmofzztLmEXbWX2uFKUfMpDSgOuTRsQHzgCUA187ewSideL51te0Q7DiVfLwQFZHAc5YNDlU4CCoK+VyLHQYZVqWSD0E05+3a6Q1G6cTzXatu/gAi7ay+1wpSj5lIaZNaAADRswH/2Q=="
const EmptyPasses   = "/0//UQApQAAAAAAIAAAACAAAAAAAAAAAAAAACAAAAAgAAAAAAAAAAAABBwEB/1AACAACAAAAAv9SAAwAAAACAAAEBEAB/1wABCA4/5AACgAAAAAAXgAB/5PDoADzpQDXzt7BKJ14vnW17RDsOJV8vBAVkcBzlg0OVTgIKgr5XIsdBhlWpZIPQTTn7drpDUbpxPNdq27+ACLtrL7XClKPmUhpk1oAANGzAf/Z"
const MixedBlocks   = "/0//UQApQAAAAAAQAAAACAAAAAAAAAAAAAAACAAAAAgAAAAAAAAAAAABBwEB/1AACAACAAAAAv9SAAwAAAABAAAEBMAB/1wABCA4/5AACgAAAAAAWwAB/5PAvkrXzt7BKJ14vnW17RDsOJV8vBAVkcBzlg0OVTgIKgr5XIsdBhlWpZIPQTTn7drpDUbpxPNdq27+ACLtrL7XClKPmUhpk1oAANGzAf+QAAoAAQAAAEwAAf+T/tOwBJ7rqjVOZbvWrKaK06iQJ0dif8KzZibZUnqUNp/+Lx3/VAXA1AozMfe0LYiWWOqhH5jr21VVVLgOqx//2Q=="
const RegionShift   = "/0//UQApQAAAAAAIAAAACAAAAAAAAAAAAAAACAAAAAgAAAAAAAAAAAABBwEB/1AACAACAAAAAv9SAAwAAAABAAAEBEAB/1wABCBA/5AACgAAAAAAhwAB/14ABQAAB/+TwAC9uP9rf+e/9z/4j/7pf+L/fNbVtkOw/3F/6p/8P/4vf+Jf8Y8EAA/gAFbABocq/I8/8af+0T/09/1d/0UdwAIkDIMqlXz4B/9o/s7/bf963/n3/oNRIA1IBJ6Ad626+QANrL9YSlHyQGmTWjnA0bEB/9k="

func assertRamp(encoded: string, width: s32)
{
    let bytes = expect Base64.decode(encoded)
    let image = expect Image.decode("ramp.j2c", bytes.toSlice())
    assertImage(image, width, 8, .Gray8)
    for y in 8_u64
    {
        for x in cast(u64, width)
        {
            Swag.require(image.pixels[(7 - y) * cast(u64, width) + x] == (x * 13 + y * 29) % 200 + 20)
        }
    }
}

#test
{
    // The first layer codes half values. The second one codes the block again for its last bit plane.
    assertRamp(CleanupPasses, 8)

    // The passes of the first layer have no data.
    assertRamp(EmptyPasses, 8)

    // One tile has a high-throughput block and the other one an arithmetic-coded block.
    assertRamp(MixedBlocks, 16)

    // The left half is a region of interest, and the other coefficients use every bit below the shift.
    assertRamp(RegionShift, 8)
}
