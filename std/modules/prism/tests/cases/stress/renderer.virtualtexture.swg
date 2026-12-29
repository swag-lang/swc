#global private

using Core, Cook.VirtualTexture

// Cook an 8K atlas, read independent pages and keep its active subset in a fixed-size cache.
#[Swag.TestTag("stress")]
#test
{
    const AtlasSize = 8192_u32
    var image = Pixel.Image.create(cast(s32, AtlasSize), cast(s32, AtlasSize), .RGBA8)
    Memory.clear(image.pixels.storage(), image.byteCount)
    for y in AtlasSize
    {
        for x in AtlasSize
        {
            image.pixels[cast(u64, (AtlasSize - 1 - y) * AtlasSize + x) * 4] = codeAt(x, y)
        }
    }

    var files = documentFiles()
    let path  = files.write("paged-8k.swagpack", [])
    expect Cook.VirtualTexture.cook(path.toString(), ref image, {format: .R8, usage: .Scalar})
    let index = expect Streaming.Pack.Index.load(path.toString())
    let layout = expect describe(ref index)
    Swag.require(layout.width() == AtlasSize and layout.height() == AtlasSize)
    Swag.require(layout.levels() == 14 and layout.tailMip() == 6)
    Swag.require(index.resourceCount() == 4096 + 1024 + 256 + 64 + 16 + 4 + 8)
    var file = Streaming.FileSource.create({threads: 1})
    var source: Streaming.Pack.Source
    source.open(index, path.toString(), ref file)
    let tail = expect readPage(ref source, {6, 0, 0})
    Swag.require(tail.coord.mip == 6 and tail.extent.width == 128 and tail.extent.height == 128)
    let gutter = layout.options().gutter
    for sample in 128_u32
    {
        let address = (sample * 1181 + 4095) & 4095
        let x = address & 63
        let y = address >> 6
        let page = expect readPage(ref source, {0, x, y})
        Swag.require(page.coord.mip == 0 and page.coord.x == x and page.coord.y == y)
        let width = page.extent.storedWidth
        let first = cast(u64, gutter * width + gutter)
        Swag.require(page.bytes[first] == codeAt(x * 128, y * 128))
        let left = (x * 128 + AtlasSize - 1) % AtlasSize
        Swag.require(page.bytes[first - 1] == codeAt(left, y * 128))
    }

    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    var atlas: Streaming.VirtualTextureAtlas
    expect atlas.open(device, ref source, 9, budget: 1024 * 1024)
    Swag.require(expect atlas.makeResident({0, 0, 0}))
    Swag.require(expect atlas.makeResident({0, 63, 63}))
    Swag.require(atlas.allocatedBytes() < 1024 * 1024)
    Console.printf("8K virtual texture atlas and page table allocate % bytes\n", atlas.allocatedBytes())
}

func codeAt(x, y: u32)->u8 => cast(u8, (x * 13 + y * 37 + (x >> 7) + (y >> 7) * 11) & 255)
