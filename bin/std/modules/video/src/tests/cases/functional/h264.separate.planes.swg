#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Errors

const SeparateWidth  = 48_s32
const SeparateHeight = 32_s32
const SeparatePlane  = cast(u64, SeparateWidth * SeparateHeight)
const SeparateFrame  = 3 * SeparatePlane
const SeparateCount  = 4_u64
const SeparateInput  = "jm19-separate-planes-idr-cavlc.h264"
const SeparateGolden = "jm19-separate-planes-idr-cavlc.yuv"

// JM codes each of these IDR pictures as three independent full-size slices.
#test
{
    let savedWorkers = Swag.workerCount()
    defer Swag.setWorkerCount(savedWorkers)
    Swag.setWorkerCount(4)

    var reader        = expect Reader.open(videoFixturePath(SeparateInput))
    let referencePath = Path.combine(testSourceRoot(#curlocation), "goldens", SeparateGolden)
    let expected      = expect File.readAllBytes(referencePath.toString())
    Swag.require(reader.width() == SeparateWidth and reader.height() == SeparateHeight)
    Swag.require(reader.hasPlanarFrames() and reader.frameCount() == SeparateCount)
    Swag.require(expected.count == SeparateCount * SeparateFrame)

    var picture: PlanarFrame
    for rank in [0_u64, 1, 2, 3, 0, 3, 1]
    {
        expect reader.decodeFramePlanesInto(ref picture, rank)
        Swag.require(reader.syncFrameAt(rank) == rank)
        Swag.require(picture.isValid() and picture.chromaShift == 0)
        Swag.require(picture.luma.count == SeparatePlane and
                     picture.chromaB.count == SeparatePlane and
                     picture.chromaR.count == SeparatePlane)
        let source = expected.storage() + rank * SeparateFrame
        Swag.require(Memory.compare(picture.luma.storage(), source, SeparatePlane) == 0)
        Swag.require(Memory.compare(picture.chromaB.storage(), source + SeparatePlane, SeparatePlane) == 0)
        Swag.require(Memory.compare(picture.chromaR.storage(), source + 2 * SeparatePlane, SeparatePlane) == 0)
    }
}

// End the stream after the second full plane of its first IDR picture.
#test
{
    let bytes  = expect File.readAllBytes(videoFixturePath(SeparateInput))
    var source = ByteSource.openMemory(bytes.toSlice())
    var scanner: AnnexBScanner
    expect scanner.open(ref source)

    var sliceCount = 0_u32
    var unit: AnnexBNal
    while expect scanner.next(ref source, ref unit)
    {
        expect source.seek(unit.payload)
        let nal = expect source.readByte()
        if (nal & 31) == 5
        {
            sliceCount += 1
            if sliceCount == 3
            {
                break
            }
        }
    }

    Swag.require(sliceCount == 3)
    var reader = expect Reader.openMemory("incomplete-planes.h264", bytes.toSlice()[until unit.start])
    var picture:  PlanarFrame
    var rejected: Swag.Error
    discard catch reader.decodeFramePlanesInto(ref picture, 0) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
    Swag.require(not picture.isValid())
}

// A reference P picture follows the separate-plane IDR in one CAVLC slice per plane.
#test
{
    const Input  = "jm19-separate-planes-idr-p-cavlc.h264"
    const Golden = "jm19-separate-planes-idr-p-cavlc.yuv"
    const Count  = 4_u64

    var reader        = expect Reader.open(videoFixturePath(Input))
    let referencePath = Path.combine(testSourceRoot(#curlocation), "goldens", Golden)
    let expected      = expect File.readAllBytes(referencePath.toString())
    Swag.require(reader.width() == SeparateWidth and reader.height() == SeparateHeight)
    Swag.require(reader.hasPlanarFrames() and reader.frameCount() == Count)
    Swag.require(reader.syncFrameAt(0) == 0 and reader.syncFrameAt(1) == Count)
    Swag.require(expected.count == Count * SeparateFrame)

    var picture: PlanarFrame
    for rank in [0_u64, 1, 3, 2, 1, 0, 3]
    {
        expect reader.decodeFramePlanesInto(ref picture, rank)
        Swag.require(reader.syncFrameAt(rank) == (rank == 0 ? 0_u64 : Count))
        Swag.require(picture.isValid() and picture.chromaShift == 0)
        let source = expected.storage() + rank * SeparateFrame
        Swag.require(Memory.compare(picture.luma.storage(), source, SeparatePlane) == 0)
        Swag.require(Memory.compare(picture.chromaB.storage(), source + SeparatePlane, SeparatePlane) == 0)
        Swag.require(Memory.compare(picture.chromaR.storage(), source + 2 * SeparatePlane, SeparatePlane) == 0)
    }
}

// A P picture with only two plane slices cannot be reconstructed or published.
#test
{
    const Input = "jm19-separate-planes-idr-p-cavlc.h264"
    let bytes  = expect File.readAllBytes(videoFixturePath(Input))
    var source = ByteSource.openMemory(bytes.toSlice())
    var scanner: AnnexBScanner
    expect scanner.open(ref source)

    var planeCount = 0_u32
    var unit: AnnexBNal
    while expect scanner.next(ref source, ref unit)
    {
        expect source.seek(unit.payload)
        let nal = expect source.readByte()
        if (nal & 31) == 1
        {
            planeCount += 1
            if planeCount == 3
            {
                break
            }
        }
    }

    Swag.require(planeCount == 3)
    var reader = expect Reader.openMemory("incomplete-p-planes.h264", bytes.toSlice()[until unit.start])
    Swag.require(reader.frameCount() == 2)
    var firstPicture: PlanarFrame
    expect reader.decodeFramePlanesInto(ref firstPicture, 0)
    var incompletePicture: PlanarFrame
    var rejected: Swag.Error
    discard catch reader.decodeFramePlanesInto(ref incompletePicture, 1) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
    Swag.require(not incompletePicture.isValid())
}

// The separate-plane CABAC case reuses JM's procedural source and adds reference entropy coverage.
#test
{
    const Input  = "jm19-separate-planes-idr-p-cabac.h264"
    const Golden = "jm19-separate-planes-idr-p-cabac.yuv"
    const Count  = 4_u64

    var reader        = expect Reader.open(videoFixturePath(Input))
    let referencePath = Path.combine(testSourceRoot(#curlocation), "goldens", Golden)
    let expected      = expect File.readAllBytes(referencePath.toString())
    Swag.require(reader.width() == SeparateWidth and reader.height() == SeparateHeight)
    Swag.require(reader.hasPlanarFrames() and reader.frameCount() == Count)
    Swag.require(expected.count == Count * SeparateFrame)

    var picture: PlanarFrame
    for rank in [0_u64, 1, 2, 3, 0, 3, 1]
    {
        expect reader.decodeFramePlanesInto(ref picture, rank)
        Swag.require(reader.syncFrameAt(rank) == (rank == 0 ? 0_u64 : Count))
        let source = expected.storage() + rank * SeparateFrame
        Swag.require(Memory.compare(picture.luma.storage(), source, SeparatePlane) == 0)
        Swag.require(Memory.compare(picture.chromaB.storage(), source + SeparatePlane, SeparatePlane) == 0)
        Swag.require(Memory.compare(picture.chromaR.storage(), source + 2 * SeparatePlane, SeparatePlane) == 0)
    }
}

// JM's CAVLC picture splits each separate colour plane into two full-coverage slices.
#test
{
    const Input  = "jm19-separate-planes-idr-p-multislice-cavlc.h264"
    const Golden = "jm19-separate-planes-idr-p-multislice-cavlc.yuv"
    const Count  = 4_u64

    var reader        = expect Reader.open(videoFixturePath(Input))
    let referencePath = Path.combine(testSourceRoot(#curlocation), "goldens", Golden)
    let expected      = expect File.readAllBytes(referencePath.toString())
    Swag.require(reader.width() == SeparateWidth and reader.height() == SeparateHeight)
    Swag.require(reader.hasPlanarFrames() and reader.frameCount() == Count)
    Swag.require(reader.syncFrameAt(0) == 0 and reader.syncFrameAt(1) == Count)
    Swag.require(expected.count == Count * SeparateFrame)

    var picture: PlanarFrame
    for rank in [0_u64, 1, 3, 2, 1, 0, 3]
    {
        expect reader.decodeFramePlanesInto(ref picture, rank)
        Swag.require(reader.syncFrameAt(rank) == (rank == 0 ? 0_u64 : Count))
        let source = expected.storage() + rank * SeparateFrame
        Swag.require(Memory.compare(picture.luma.storage(), source, SeparatePlane) == 0)
        Swag.require(Memory.compare(picture.chromaB.storage(), source + SeparatePlane, SeparatePlane) == 0)
        Swag.require(Memory.compare(picture.chromaR.storage(), source + 2 * SeparatePlane, SeparatePlane) == 0)
    }
}

// A P picture with only the first plane's two slices cannot be reconstructed or published.
#test
{
    const Input = "jm19-separate-planes-idr-p-multislice-cavlc.h264"
    let bytes  = expect File.readAllBytes(videoFixturePath(Input))
    var source = ByteSource.openMemory(bytes.toSlice())
    var scanner: AnnexBScanner
    expect scanner.open(ref source)

    var sliceCount = 0_u32
    var unit: AnnexBNal
    while expect scanner.next(ref source, ref unit)
    {
        expect source.seek(unit.payload)
        let nal = expect source.readByte()
        if (nal & 31) == 1 or (nal & 31) == 5
        {
            sliceCount += 1
            if sliceCount == 9
            {
                break
            }
        }
    }

    Swag.require(sliceCount == 9)
    var reader = expect Reader.openMemory("incomplete-multislice-planes.h264", bytes.toSlice()[until unit.start])
    Swag.require(reader.frameCount() == 2)
    var firstPicture: PlanarFrame
    expect reader.decodeFramePlanesInto(ref firstPicture, 0)
    var incompletePicture: PlanarFrame
    var rejected: Swag.Error
    discard catch reader.decodeFramePlanesInto(ref incompletePicture, 1) into rejected
    Swag.require(rejected.value() is InvalidFormatError)
    Swag.require(not incompletePicture.isValid())
}

// JM's CABAC picture splits each separate colour plane into two full-coverage slices.
#test
{
    const Input  = "jm19-separate-planes-idr-p-multislice-cabac.h264"
    const Golden = "jm19-separate-planes-idr-p-multislice-cabac.yuv"
    const Count  = 4_u64

    var reader        = expect Reader.open(videoFixturePath(Input))
    let referencePath = Path.combine(testSourceRoot(#curlocation), "goldens", Golden)
    let expected      = expect File.readAllBytes(referencePath.toString())
    Swag.require(reader.width() == SeparateWidth and reader.height() == SeparateHeight)
    Swag.require(reader.hasPlanarFrames() and reader.frameCount() == Count)
    Swag.require(reader.syncFrameAt(0) == 0 and reader.syncFrameAt(1) == Count)
    Swag.require(expected.count == Count * SeparateFrame)

    var picture: PlanarFrame
    for rank in [0_u64, 1, 3, 2, 1, 0, 3]
    {
        expect reader.decodeFramePlanesInto(ref picture, rank)
        Swag.require(reader.syncFrameAt(rank) == (rank == 0 ? 0_u64 : Count))
        let source = expected.storage() + rank * SeparateFrame
        Swag.require(Memory.compare(picture.luma.storage(), source, SeparatePlane) == 0)
        Swag.require(Memory.compare(picture.chromaB.storage(), source + SeparatePlane, SeparatePlane) == 0)
        Swag.require(Memory.compare(picture.chromaR.storage(), source + 2 * SeparatePlane, SeparatePlane) == 0)
    }
}
