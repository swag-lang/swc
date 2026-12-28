#global private

// Advent of Code 2024 Day 9: compact a fragmented disk map by moving file
// blocks into free gaps, then compute a position-weighted checksum.
// Exercises: using on struct fields, namespace, #assert/#typeof, anonymous
// struct returns, default parameter values, break-to-label, C-style for.

const MaxBlocks = 131072_u32
const FreeId    = 0xFFFF_u16

const SampleInput  = "2333133121414131402"
const SmallInput   = "12345"
const TrivialInput = "9"

namespace DiskLayout
{
    struct Span
    {
        fileId: u16
        length: u16
    }

    struct DiskMap
    {
        using base: DiskMapData
    }

    struct DiskMapData
    {
        blocks:     maybe [*] u16
        blockCount: u32
        fileCount:  u16
    }

    func initDiskMap(capacity: u32 = MaxBlocks)->DiskMap
    {
        var result: DiskMap
        result.blocks = cast(maybe [*] u16, testAlloc(cast(u64, capacity) * cast(u64, #sizeof(u16))))
        Swag.assert(result.blocks != null)
        result.blockCount = 0
        result.fileCount  = 0
        return result
    }

    func freeDiskMap(dm: DiskMap)
    {
        if dm.blocks
        {
            testFree(dm.blocks)
        }
    }

    func copyDiskMap(src: DiskMap, capacity: u32 = MaxBlocks)->DiskMap
    {
        var result = initDiskMap(capacity)
        result.blockCount = src.blockCount
        result.fileCount  = src.fileCount
        let dstBlocks = unwrap result.blocks
        let srcBlocks = unwrap src.blocks
        for index in src.blockCount
        {
            dstBlocks[cast(u32, index)] = srcBlocks[cast(u32, index)]
        }
        return result
    }

    func parseDiskMap(text: string)->DiskMap
    {
        let bytes  = cast([..] const u8, text)
        var result = initDiskMap()
        let blocks = unwrap result.blocks
        var currentFileId: u16

        for index in bytes.count
        {
            let ch = bytes[index]
            if ch < '0' or ch > '9'
            {
                continue
            }

            let runLength = cast(u32, (ch - '0'))
            let isFile    = (index & 1) == 0

            #assert(#typeof(isFile) == bool)
            #assert(#typeof(runLength) == u32)

            let blockId = isFile ? currentFileId : FreeId
            for _ in runLength
            {
                Swag.assert(result.blockCount < MaxBlocks)
                blocks[result.blockCount] = blockId
                result.blockCount         += 1
            }

            if isFile
            {
                currentFileId += 1
            }
        }

        result.fileCount = currentFileId
        return result
    }

    func blockAt(dm: DiskMap, pos: u32)->u16
    {
        Swag.assert(pos < dm.blockCount)
        let blocks = unwrap dm.blocks
        return blocks[pos]
    }
}

// ---------------------------------------------------------------------------
// Part 1: block-level compaction (move one block at a time from end to
// leftmost free slot)
// ---------------------------------------------------------------------------

namespace Compaction
{
    using DiskLayout

    func compactBlocks(dm: *DiskMap)
    {
        if dm.blockCount < 2
        {
            return
        }

        var left: u32
        var right  = dm.blockCount - 1
        let blocks = unwrap dm.blocks

        scope(Outer)
        for
        {
            while left < right and blocks[left] != FreeId
            {
                left += 1
            }
            while right > left and blocks[right] == FreeId
            {
                right -= 1
            }
            if left >= right
            {
                break to Outer
            }

            blocks[left]  = blocks[right]
            blocks[right] = FreeId
            left          += 1
            right         -= 1
        }
    }

    func compactWholeFiles(dm: *DiskMap)
    {
        if dm.fileCount == 0
        {
            return
        }

        var fileId = dm.fileCount - 1
        for
        {
            var fileStart: u32
            var fileLen:   u32
            findFileSpan(dm, fileId, ref fileStart, ref fileLen)

            if fileLen > 0
            {
                var gapStart: u32
                var gapLen:   u32
                if findGap(dm, fileLen, fileStart, ref gapStart, ref gapLen)
                {
                    moveFileToGap(dm, fileStart, fileLen, gapStart)
                }
            }

            if fileId == 0
            {
                break
            }
            fileId -= 1
        }
    }

    func findFileSpan(dm: DiskMap, fileId: u16, outStart: *u32, outLen: *u32)
    {
        deref outStart = 0
        deref outLen   = 0
        let blocks = unwrap dm.blocks
        for var i = cast(s64, dm.blockCount) - 1; i >= 0; i -= 1
        {
            if blocks[cast(u32, i)] == fileId
            {
                deref outStart = cast(u32, i)
                deref outLen   += 1
            }
            else if deref outLen > 0
            {
                break
            }
        }
    }

    func findGap(dm: DiskMap, minLen: u32, beforePos: u32, outStart: *u32, outLen: *u32)->bool
    {
        var pos: u32
        let blocks = unwrap dm.blocks
        while pos < beforePos
        {
            if blocks[pos] != FreeId
            {
                pos += 1
                continue
            }

            var gapLen: u32
            let gapStart = pos
            while pos < beforePos and blocks[pos] == FreeId
            {
                gapLen += 1
                pos    += 1
            }

            if gapLen >= minLen
            {
                deref outStart = gapStart
                deref outLen   = gapLen
                return true
            }
        }

        return false
    }

    func moveFileToGap(dm: *DiskMap, fileStart, fileLen, gapStart: u32)
    {
        let blocks = unwrap dm.blocks
        for index in fileLen
        {
            let offset = cast(u32, index)
            blocks[gapStart + offset]  = blocks[fileStart + offset]
            blocks[fileStart + offset] = FreeId
        }
    }
}

// ---------------------------------------------------------------------------
// Checksum and report
// ---------------------------------------------------------------------------

namespace Checksum
{
    using DiskLayout

    func compute(dm: DiskMap)->u64
    {
        var total: u64
        let blocks = unwrap dm.blocks
        for index in dm.blockCount
        {
            let pos = cast(u32, index)
            let blk = blocks[pos]
            if blk != FreeId
            {
                total += cast(u64, pos) * cast(u64, blk)
            }
        }
        return total
    }
}

struct DiskReport
{
    blockCount:        u32
    fileCount:         u16
    checksumBlocks:    u64
    checksumWholeFile: u64
}

func analyzeDisk(text: string)->DiskReport
{
    using DiskLayout
    using Compaction
    using Checksum

    var original = parseDiskMap(text)
    defer freeDiskMap(original)

    var result: DiskReport
    result.blockCount = original.blockCount
    result.fileCount  = original.fileCount

    var blockCopy = copyDiskMap(ref original)
    defer freeDiskMap(blockCopy)
    compactBlocks(ref blockCopy)
    result.checksumBlocks = compute(ref blockCopy)

    var fileCopy = copyDiskMap(ref original)
    defer freeDiskMap(fileCopy)
    compactWholeFiles(ref fileCopy)
    result.checksumWholeFile = compute(ref fileCopy)

    return result
}

func getSpanInfo(text: string)->struct {spanCount: u32, firstFree: u32}
{
    using DiskLayout
    let dm = parseDiskMap(text)
    defer freeDiskMap(dm)

    var spanCount: u32
    var firstFree: u32
    var prevId    = cast(u32, FreeId) + 1
    var foundFree = false
    let blocks    = unwrap dm.blocks
    for index in dm.blockCount
    {
        let pos = cast(u32, index)
        let blk = blocks[pos]
        if cast(u32, blk) != prevId
        {
            spanCount += 1
            prevId    = cast(u32, blk)
        }
        if not foundFree and blk == FreeId
        {
            firstFree = pos
            foundFree = true
        }
    }

    return {spanCount: spanCount, firstFree: firstFree}
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

#test
{
    let sample = analyzeDisk(SampleInput)

    Swag.require(sample.blockCount == 42_u32)
    Swag.require(sample.fileCount == 10_u16)
    Swag.require(sample.checksumBlocks == 1928_u64)
    Swag.require(sample.checksumWholeFile == 2858_u64)
}

#test
{
    let small = analyzeDisk(SmallInput)

    Swag.require(small.blockCount == 15_u32)
    Swag.require(small.fileCount == 3_u16)
    Swag.require(small.checksumBlocks == 60_u64)

    let info = getSpanInfo(SmallInput)
    Swag.require(info.spanCount == 5_u32)
    Swag.require(info.firstFree == 1_u32)
}

#test
{
    let trivial = analyzeDisk(TrivialInput)

    Swag.require(trivial.blockCount == 9_u32)
    Swag.require(trivial.fileCount == 1_u16)
    Swag.require(trivial.checksumBlocks == 0_u64)
    Swag.require(trivial.checksumWholeFile == 0_u64)
}
