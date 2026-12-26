#global #[Swag.StrictSafety]

//! Locates the channel planes of a decoded OpenEXR chunk and copies them into an image.
//
#global namespace Exr

using Core, Core.Math

// One channel of a decoded chunk. When every channel of a part has one sample per pixel, planes
// interleave by row as they do in the file. Otherwise each plane is stored contiguously.
struct ChunkPlane
{
    pixelType:   u32
    ySampling:   u64
    sampleBytes: u64
    width, rows: u64
    firstRow:    u64     // Row of the plane's first sample in its complete channel.
    offset:      u64
    stride:      u64     // Bytes between consecutive rows of this plane.
}

// Computes the planes of a chunk and returns the size of their samples.
func layoutPlanes(channels: [..] const Channel, width, firstRow, rows: u64, unitSampling: bool, planes: *Array!{ChunkPlane})->u64
    where ends planes
{
    planes.clear()
    var bytes, rowBytes: u64
    for ref channel in channels
    {
        var plane: ChunkPlane = {pixelType: channel.pixelType, ySampling: channel.ySampling}
        plane.sampleBytes = channel.pixelType == HalfSamples ? 2 : 4
        plane.width       = width / channel.xSampling
        plane.firstRow    = (firstRow + plane.ySampling - 1) / plane.ySampling
        plane.rows        = (firstRow + rows + plane.ySampling - 1) / plane.ySampling - plane.firstRow
        plane.stride      = plane.width * plane.sampleBytes
        plane.offset      = unitSampling ? rowBytes : bytes
        rowBytes          += plane.stride
        bytes             += plane.stride * plane.rows
        planes.add(plane)
    }

    if unitSampling
    {
        for ref plane in planes
        {
            plane.stride = rowBytes
        }
    }

    return bytes
}

// Gathers the row-interleaved samples of a chunk with subsampled channels into contiguous planes.
func separatePlanes(source: [..] const u8, planes: [..] const ChunkPlane, firstRow, rows: u64, output: *Array!{u8})
    where ends output.buffer
{
    output.resizeUninitialized(source.count)
    var offset: u64
    for row in firstRow until firstRow + rows
    {
        for ref plane in planes where row % plane.ySampling == 0
        {
            let target = plane.offset + (row / plane.ySampling - plane.firstRow) * plane.stride
            Slice.copy(output.toSlice()[target until target + plane.stride], source[offset until offset + plane.stride])
            offset += plane.stride
        }
    }
}

// Converts one sample to a float. Integers above 2^24 round to the nearest representable value.
#[Swag.Inline]
func readSample(bytes: [..] const u8, offset: u64, pixelType: u32)->f32
{
    switch pixelType
    {
    case HalfSamples:  return halfToFloat(Math.readLittleEndian!{u16}(bytes, offset))
    case FloatSamples: return readF32(bytes, offset)
    default: return cast(f32, Math.readLittleEndian!{u32}(bytes, offset))
    }
}

// Copies one plane into every `step`-th component of an image whose rows run from bottom to top.
private func writePlane(image: *Image, source: [..] const u8, plane: ChunkPlane, firstX, component, step: u64)
{
    let half = image.pixelFormat.bitDepth() == 16
    for row in plane.rows
    {
        let input  = source[plane.offset + row * plane.stride to]
        let output = image.pixels.toSlice()[(cast(u64, image.height) - 1 - plane.firstRow - row) * cast(u64, image.rowStride) to]
        if half
        {
            for x in plane.width
            {
                Slice.storeAt(output, ((firstX + x) * step + component) * 2, canonicalHalf(Math.readLittleEndian!{u16}(input, x * 2)))
            }

            continue
        }

        for x in plane.width
        {
            Slice.storeAt(output, ((firstX + x) * step + component) * 4, readSample(input, x * plane.sampleBytes, plane.pixelType))
        }
    }
}

// Copies the members of a group that the packed row writers do not cover.
func writeGroupPlanes(image: *Image, group: *const ChannelGroup, source: [..] const u8, planes: [..] const ChunkPlane, firstX: u64, chroma: maybe *ChromaPlanes)
{
    let step = cast(u64, image.pixelFormat.channels())
    for slot in GroupMembers
    {
        let member = group.members[slot]
        if member == NoChannel
        {
            continue
        }

        let plane = planes[member]
        if slot < AlphaMember
        {
            writePlane(image, source, plane, firstX, slot, step)
        }
        else if slot == AlphaMember
        {
            writePlane(image, source, plane, firstX, step - 1, step)
        }
        else if chroma
        {
            chroma.store(slot - LumaMember, source, plane, firstX)
        }
        else
        {
            writePlane(image, source, plane, firstX, 0, step)
        }
    }
}
