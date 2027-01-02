#global private

using Core, Core.Math

// GPU bytes of the levels of a streamed test texture, RGBA8: its tail, levels 128 down to 1,
// and its level zero.
const TailBytes  = 87_380_u64
const LevelBytes = 262_144_u64

// Every uncompressed mip is stored top first, even though the next one is filtered from
// the image's bottom-first rows.
#test
{
    var image = Pixel.Image.create(1, 4, .RGBA8)
    let pixels: [16] u8 = [20, 40, 60, 80, 40, 60, 80, 100,
                           140, 160, 180, 200, 200, 220, 240, 240]
    Memory.copy(image.pixels.storage(), pixels.buffer, pixels.count)

    let cook   = TextureCook.create(true, .Rgba8, linearLight: false)
    let cooked = expect cook.cook(image)
    let finest: [16] u8 = [200, 220, 240, 240, 140, 160, 180, 200,
                           40, 60, 80, 100, 20, 40, 60, 80]
    let middle: [8] u8 = [170, 190, 210, 220, 30, 50, 70, 90]
    let tail:   [4] u8 = [100, 120, 140, 155]
    Swag.require(cooked.format == .Rgba8 and cooked.levels.count == 3)
    Swag.require(cooked.levels[0].toSlice() == finest)
    Swag.require(cooked.levels[1].toSlice() == middle)
    Swag.require(cooked.levels[2].toSlice() == tail)
    Swag.require(image.pixels.toSlice() == pixels)
}

// A one-row color texture averages RGB in linear light and alpha in byte space.
#test
{
    var image = Pixel.Image.create(5, 1, .RGBA8)
    let pixels: [20] u8 = [0, 0, 0, 0, 255, 255, 255, 1,
                           32, 96, 192, 254, 32, 96, 192, 255, 255, 255, 255, 0]
    Memory.copy(image.pixels.storage(), pixels.buffer, pixels.count)

    let cook   = TextureCook.create(true, .Rgba8, linearLight: true)
    let cooked = expect cook.cook(image)

    // The two boxes have source weights (2, 2, 1) and (1, 2, 2) over five.
    let middle: [8] u8 = [170, 174, 188, 51, 171, 182, 220, 153]
    Swag.require(cooked.levels.count == 3)
    Swag.require(cooked.levels[0].toSlice() == pixels)
    Swag.require(cooked.levels[1].toSlice() == middle)
}

// A wide image crosses strip boundaries and ends with a partial strip. Each row
// repeats one texel, so its filtered rows must match the single-column path.
#test
{
    var column = Pixel.Image.create(1, 299, .RGBA8)
    var wide   = Pixel.Image.create(515, 299, .RGBA8)
    for ref byte, index in column.pixels
    {
        deref byte = cast(u8, (index * 37) & 255)
    }

    for ref byte, index in wide.pixels
    {
        deref byte = column.pixels[index / (515 * 4) * 4 + index % 4]
    }

    for linear in [false, true]
    {
        let cook     = TextureCook.create(true, .Rgba8, linearLight: linear)
        let expected = expect cook.cook(column)
        let actual   = expect cook.cook(wide)
        let middle   = actual.levels[1].toSlice()
        Swag.require(middle.count == 257 * 149 * 4)
        for byte, index in middle
        {
            Swag.require(byte == expected.levels[1][index / (257 * 4) * 4 + index % 4])
        }
    }
}

// Odd sides drop the bottom row and the right column. Compare every level
// with filtering in the native image order and flipping only for storage.
#test
{
    var source = Pixel.Image.create(519, 301, .RGBA8)
    for ref byte, index in source.pixels
    {
        deref byte = cast(u8, (index * 53 + (index >> 7)) & 255)
    }

    let curve = SrgbCurve.create()
    for linear in [false, true]
    {
        let cook   = TextureCook.create(true, .Rgba8, linearLight: linear)
        let cooked = expect cook.cook(source)
        var level  = source
        for bytes, index in cooked.levels
        {
            let expected = level.flipped()
            Swag.require(bytes.toSlice() == expected.pixels.toSlice())
            if index + 1 < cooked.levels.count
            {
                level = halve(ref level, linear ? ref curve : null)
            }
        }
    }
}

// The cooked tail and each finer mip are read into the caller's buffer. Only the shared path
// hands those bytes to the loader for verification.
#test
{
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    var cache: Cook.Cache
    cache.open({tiers: [{path: directory}]})

    // The tail spans two chunks and the odd-sized fine mips have alignment gaps between them.
    var image = Pixel.Image.create(515, 515, .RGBA8)
    for ref byte, index in image.pixels
    {
        deref byte = cast(u8, (index * 53 + (index >> 7)) & 255)
    }

    var cook = TextureCook.create(true, .Rgba8, linearLight: false)
    var key  = Cook.KeyBuilder.create(TextureCook.cooker())
    cook.key = key.finish()
    let cooked = expect cook.cook(image)
    cook.write(cooked, ref cache)

    let path     = cache.localPath(TextureCook.cooker(), cook.key)
    let bytes    = expect File.readAllBytes(path)
    let index    = expect Streaming.Pack.Index.parse(bytes.toSlice())
    let resource = index.find(TextureCook.Resource)
    let levels   = cast(u32, cooked.levels.count)
    let tail     = ImageStreaming.tailLevel(cooked.width, cooked.height, levels)
    let detailPath = cache.localPath(TextureCook.mip0Cooker(), cook.key)
    let detailBytes = expect File.readAllBytes(detailPath)
    let detailIndex = expect Streaming.Pack.Index.parse(detailBytes.toSlice())
    let detail = detailIndex.find(TextureCook.Resource)
    Swag.require(index.partCount(resource) == levels - 1 and detailIndex.partCount(detail) == 1)
    var file: Streaming.MemorySource
    file.add(path, bytes.toSlice())
    file.add(detailPath, detailBytes.toSlice())
    for localTexture in [false, true]
    {
        var source: Streaming.Pack.Source
        source.open(index, path, ref file, localTexture)
        var mip0: Streaming.Pack.Source
        mip0.open(detailIndex, detailPath, ref file, localTexture)
        for level in tail + 1
        {
            let reader: Streaming.ISource = level == 0 ? ref mip0 : ref source
            let part = level == 0 ? detailIndex.part(detail, 0) : index.part(resource, levels - 1 - level)
            let start = level == tail ? 0 : part.offset
            let size  = part.offset + part.size - start
            var buffer: Array!{u8}
            buffer.resize(size)
            var read = Streaming.Read{resource: TextureCook.Resource, offset: start, size, outputSize: size, destination: buffer.toSlice(), borrowedDestination: true}
            var completions: Streaming.CompletionQueue
            let requests:    [1] *Streaming.Read = [ref read]
            reader.submit(requests, ref completions)
            Swag.require(completions.reads.count == 1 and not read.failed and read.stored.isEmpty())
            Swag.require(read.chunks.isEmpty() == localTexture and read.checkInPlace != localTexture)
            if not localTexture
            {
                expect read.unpackChunks()
            }

            var offset = 0_u64
            let count  = level == tail ? levels - tail : 1
            for i in count
            {
                let mip = cooked.levels[level + count - 1 - i].toSlice()
                Swag.require(buffer.toSlice()[offset until offset + mip.count] == mip)
                offset += mip.count
            }
        }
    }
}

// A red-only use gets BC4, even when the same source file is also used for a different image.
#test
{
    var image = Pixel.Image.create(17, 9, .RGBA8)
    for texel in 17 * 9
    {
        image.pixels[texel * 4]     = cast(u8, texel)
        image.pixels[texel * 4 + 3] = 255
    }

    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path = Path.combine(directory, "scalar.png")
    discard expect File.writeAllBytes(path, expect image.encode("scalar.png"))
    var scene = texturedSquares(2, {})
    addImageFile(ref scene, path)
    addImageFile(ref scene, path)
    scene.materials[0].setTexture(.BaseColor, {})
    scene.materials[0].setTexture(.Occlusion, {texture: 0})
    scene.materials[1].setTexture(.Occlusion, {texture: 1})

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    // The cold path writes two independent packs. The warm path reads both formats from them.
    for pass in 2
    {
        var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
        expect renderer.upload(ref scene)
        drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(r: *Renderer)->bool => r.imageStreamingStats().drawable == 2)
        Swag.require(streamed(ref renderer, 0).format == .Bc4)
        Swag.require(streamed(ref renderer, 1).format == .Bc7)
        let cache = unwrap renderer.cookCache
        cache.waitPublications()
        let scalar   = streamed(ref renderer, 0)
        let key      = scalar.cook.key
        let pack     = expect Prism.Streaming.Pack.Index.load(cache.localPath(TextureCook.mip0Cooker(), key))
        let resource = pack.find(TextureCook.Resource)
        Swag.require(pack.part(resource, pack.partCount(resource) - 1).size == TextureFormat.Bc4.byteCount(17, 9))
        if pass
        {
            Swag.require(scalar.pack != null and streamed(ref renderer, 1).pack != null)
        }
    }
}

// A single large green error must reject BC1 both inside a full block and at a
// clipped edge. Smaller distributed errors can exceed the mean alone.
#test
{
    var cook = TextureCook.create(true, .Bc7, linearLight: false)
    cook.candidate = .Bc1
    var image = Pixel.Image.create(35, 11, .RGBA8)
    for variant in 4
    {
        for pixel in 385
        {
            let at = pixel * 4
            image.pixels[at]     = (pixel % 35) % 2 == 0 ? 255 : 0
            image.pixels[at + 1] = variant == 3 and (pixel / 35) % 2 == 0 ? 24 : 0
            image.pixels[at + 2] = 0
            image.pixels[at + 3] = 255
        }

        if variant == 1 or variant == 2
        {
            let outlier = variant == 1 ? 41 : 384
            image.pixels[outlier * 4 + 1] = 80
        }

        let cooked = expect cook.cook(image)
        Swag.require(cooked.format == (variant == 0 ? TextureFormat.Bc1 : TextureFormat.Bc7))
        if variant == 0
        {
            var filtered: Pixel.Image
            var level:    *const Pixel.Image = ref image
            for bytes, index in cooked.levels
            {
                let expected = expect Pixel.CompressedTextureSource.encode(deref level, .BC1)
                Swag.require(bytes.toSlice() == expected.data())
                if index + 1 < cooked.levels.count
                {
                    filtered = halve(level, null)
                    level    = ref filtered
                }
            }
        }
        else
        {
            let fallback = TextureCook.create(true, .Bc7, linearLight: false)
            let expected = expect fallback.cook(image)
            Swag.require(expected.levels.count == cooked.levels.count)
            for bytes, index in cooked.levels
            {
                Swag.require(bytes.toSlice() == expected.levels[index].toSlice())
            }
        }
    }
}

// Returns a DDS file of one level of `blocks`, stored under the four-character code `fourCc`.
func storedBlocksFile(fourCc: u32, width, height: u32, blocks: [..] const u8)->Array!{u8}
{
    var header: [32] u32
    header[0]  = 0x20534444     // DDS signature.
    header[1]  = 124
    header[2]  = 0x1007     // Caps, height, width and pixel format.
    header[3]  = height
    header[4]  = width
    header[19] = 32
    header[20] = 4     // The format is a four-character code.
    header[21] = fourCc
    header[27] = 0x1000     // Texture.
    var result: #returntype
    result.add(Swag.makeSlice(cast([*] const u8, header.buffer), #sizeof(#typeof(header))))
    result.add(blocks)
    return result
}

// A file of GPU blocks keeps its level zero byte for byte when it cooks to their format, whether
// its height fills its last row of blocks or not. Its smaller levels, and the levels of a file
// whose blocks do not fit the cook, are those of its decoded image.
#test
{
    const Bc1Code = 0x31545844_u32
    const Bc5Code = 0x32495441_u32
    for variant in 5
    {
        let normal = variant >= 3
        let width  = 36_u32
        let height = variant % 2 ? 22_u32 : 24
        var image  = Pixel.Image.create(cast(s32, width), cast(s32, height), .RGBA8)
        for texel in cast(u64, width) * height
        {
            let x = texel % width
            let y = texel / width
            image.pixels[texel * 4]     = cast(u8, x * 7)
            image.pixels[texel * 4 + 1] = cast(u8, normal ? y * 9 : x * 7)
            image.pixels[texel * 4 + 2] = cast(u8, x * 7)
            image.pixels[texel * 4 + 3] = 255
        }

        let encoded = expect Pixel.CompressedTextureSource.encode(image, normal ? .BC5 : .BC1)
        var blocks: Array!{u8}
        blocks.add(encoded.data())
        if variant == 2
        {
            // Index three of a block whose first endpoint is the smaller is transparent.
            Memory.set(blocks.storage(), 0, 4)
            Memory.set(blocks.storage() + 4, 255, 4)
        }

        let file    = storedBlocksFile(normal ? Bc5Code : Bc1Code, width, height, blocks.toSlice())
        let source  = expect readStoredBlocks(file.toSlice())
        Swag.require(source.data() == blocks.toSlice())

        var cook = TextureCook.create(true, .Bc7, linearLight: not normal)
        cook.candidate = normal ? .Bc5 : .Bc1
        let decoded  = expect cook.decodePixels(file.toSlice())
        let kept     = expect cook.cook(decoded, blocks: ref source)
        let expected = expect cook.cook(decoded)
        Swag.require(kept.format == (variant == 2 ? TextureFormat.Bc7 : cook.candidate))
        Swag.require(kept.format == expected.format and kept.levels.count == expected.levels.count)
        for level in kept.levels.count
        {
            let bytes = kept.levels[level].toSlice()
            if level or variant == 2
            {
                Swag.require(bytes == expected.levels[level].toSlice())
                continue
            }

            // Stored XY and reconstructed Z agree with their respective sources.
            Swag.require(bytes[0 until blocks.count] == blocks.toSlice())
            Swag.require(bytes[blocks.count to ] == expected.levels[level].toSlice()[blocks.count to])
        }

        // The decode of a streamed file takes the same path.
        var files: Streaming.MemorySource
        files.add("stored", file.toSlice())
        var cache: Cook.Cache
        var loader = Streaming.Loader.create({manual: true})
        cook.enabled = false
        let owner   = ref cache
        let request = loader.request({source: ref files, resource: "stored", size: file.count,
                                      parameters: cook.decodeParameters(),
                                      decode: func|owner|(context: *Streaming.DecodeContext) fail
                                      {
                                          discard try decodeCooked(context, TextureCook.fromDecode(context), owner, null)
                                      }})

        loader.waitFor(request)
        var delivered: Array!{u8}
        deliverCookedTexture(ref delivered, kept)
        Swag.require(loader.data(request) == delivered.toSlice())
        loader.release(request)
    }
}

// A single nonopaque byte in any SIMD lane or the final scalar pixel rules out BC1.
#test
{
    var cook = TextureCook.create(true, .Bc7, linearLight: false)
    cook.candidate = .Bc1
    var image = Pixel.Image.create(17, 1, .RGBA8)
    Memory.set(image.pixels.storage(), 255, image.pixels.count)
    let opaque = expect cook.cook(image)
    Swag.require(opaque.format == .Bc1)
    for pixel in 17
    {
        image.pixels[pixel * 4 + 3] = 254
        let cooked = expect cook.cook(image)
        Swag.require(cooked.format == .Bc7)
        image.pixels[pixel * 4 + 3] = 255
    }
}

// Cold cooks and cached packs agree about BC1, BC5, and the BC7 fallback. A reused
// normal map keeps its third channel when another material input also needs the image.
#test
{
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    var scene = texturedSquares(6, {})
    for index in 6
    {
        var image  = Pixel.Image.create(137, 133, .RGBA8)
        let pixels = image.pixels.storage()
        for texel in 137 * 133
        {
            let at = texel * 4
            if index == 1
            {
                const Colors: [4, 3] u8 = [[255, 0, 0], [0, 255, 0], [0, 0, 255], [255, 255, 255]]
                for channel in 3
                {
                    pixels[at + channel] = Colors[texel % 4, channel]
                }
            }
            else
            {
                pixels[at]     = index >= 2 ? 181 : 0
                pixels[at + 1] = index >= 2 ? 128 : 0
                pixels[at + 2] = index == 5 ? 13 : 255
            }

            pixels[at + 3] = 255
        }

        let path = Path.combine(directory, Format.toString("format%.png", index))
        discard expect File.writeAllBytes(path, expect image.encode("format.png"))
        addImageFile(ref scene, path)
    }

    for index in 2 until 4
    {
        scene.materials[index].setTexture(.BaseColor, {})
        scene.materials[index].setTexture(.Normal, {texture: cast(u32, index)})
    }

    scene.materials[3].setTexture(.MetallicRoughness, {texture: 3})
    scene.materials[4].alphaMode = .Mask
    scene.materials[5].setTexture(.BaseColor, {})
    scene.materials[5].setTexture(.Normal, {texture: 5})

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    const Expected: [6] TextureFormat = [.Bc1, .Bc7, .Bc5, .Bc7, .Bc7, .Bc5]
    const Normal = cast(u32, TextureSlot.Normal)
    for pass in 2
    {
        var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
        expect renderer.upload(ref scene)
        drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(r: *Renderer)->bool => r.imageStreamingStats().complete == 6)
        for format, index in Expected
        {
            let texture = streamed(ref renderer, cast(u32, index))
            Swag.require(texture.format == format)
            // Both the fresh tail and a warm hit must retain a source for
            // later detail after the first complete chain has been shown.
            Swag.require(texture.pack != null and texture.resident == 0)
        }

        let stats = renderer.imageStreamingStats()
        Swag.require(stats.bc1 == 1 and stats.bc5 == 2 and stats.bc7 == 3)
        for index in 6 where Expected[index] == .Bc5
        {
            let image = streamed(ref renderer, cast(u32, index))
            let blue  = device.texture(image.normalZ.texture.id)
            let xy    = device.texture(renderer.dataTextures[index].id)
            Swag.require(blue.format == .Bc4 and xy.format == .Bc5 and blue.levels == xy.levels)
            Swag.require(renderer.materialTable[index].mappings[Normal * 2 + 1].w == cast(f32, image.normalZ.entry.index))
            var bytes = 0_u64
            for level in blue.levels
            {
                bytes += streamedLevelBytes(.Bc5, Math.max(xy.width >> level, 1), Math.max(xy.height >> level, 1), true)
            }

            Swag.require(image.residentBytes == bytes)
        }

        Swag.require(renderer.materialTable[3].mappings[Normal * 2 + 1].w == 0)
        if pass
        {
            let normal   = streamed(ref renderer, 2)
            let previous = normal.normalZ.texture
            normal.dropTo = normal.tailFirst
            Swag.require(expect renderer.lowerResidency(unwrap renderer.imageStreaming, 2, normal))
            Swag.require(normal.resident == 1 and normal.normalZ.texture.id != previous.id)
            Swag.require(device.texture(normal.normalZ.texture.id).width == 68)
            Swag.require(renderer.materialTable[2].mappings[Normal * 2 + 1].w == cast(f32, normal.normalZ.entry.index))
            drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(r: *Renderer)->bool => r.imageStreamingStats().complete == 6)
            Swag.require(device.texture(normal.normalZ.texture.id).width == 137)

            let resident    = renderer.imageStreamingStats().resident
            let normalBytes = normal.residentBytes
            renderer.setImageStreamingActive(2, false)
            Swag.require(not normal.normalZ.texture.isValid())
            Swag.require(renderer.materialTable[2].mappings[Normal * 2 + 1].w == 0)
            Swag.require(renderer.imageStreamingStats().resident == resident - normalBytes)

            renderer.setImageStreamingActive(2, true)
            drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(r: *Renderer)->bool => r.imageStreamingStats().complete == 6)
            Swag.require(device.texture(normal.normalZ.texture.id).width == 137)
            Swag.require(renderer.materialTable[2].mappings[Normal * 2 + 1].w == cast(f32, normal.normalZ.entry.index))
        }
    }
}

// A device without BC7 still reuses an existing BC5 normal pack if it can sample both planes.
#test
{
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path = Path.combine(directory, "normal.png")
    var normal = Pixel.Image.create(137, 133, .RGBA8)
    normal.fill(Pixel.Color.fromRgb(181, 128, 230))
    discard expect File.writeAllBytes(path, expect normal.encode("normal.png"))

    var scene = texturedSquare({})
    scene.materials[0].setTexture(.BaseColor, {})
    scene.materials[0].setTexture(.Normal, {texture: 0})
    addImageFile(ref scene, path)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    var device: RecordingDevice
    let gpu: IDevice = ref device
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var key: Cook.Key
    for pass in 2
    {
        var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
        let cache = unwrap renderer.cookCache
        if pass
        {
            // Model per-format capabilities in the same path that selects the texture recipe.
            let images = ImageStreaming.create(gpu.features(), cache, true)
            images.sampled &= ~((1_u64 << cast(u64, TextureFormat.Bc7)) | (1_u64 << cast(u64, TextureFormat.Bc7Srgb)))
            renderer.imageStreaming = images
        }

        expect renderer.upload(ref scene)
        drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(r: *Renderer)->bool => r.imageStreamingStats().complete == 1)
        cache.waitPublications()
        let texture = streamed(ref renderer, 0)
        Swag.require(texture.cook.format == (pass ? TextureFormat.Rgba8 : .Bc7))
        Swag.require(texture.format == .Bc5 and device.texture(texture.normalZ.texture.id).format == .Bc4)
        let stats = cache.stats()
        Console.printf("normal profile % key % cache hits % publications %\n",
                       pass, texture.cook.key.toString(), stats.localHits, stats.published)
        if pass
        {
            Swag.require(texture.cook.key == key and texture.pack != null)
            Swag.require(stats.localHits > 0 and not stats.published)
        }
        else
        {
            key = texture.cook.key
            Swag.require(not key.isEmpty() and stats.published > 0)
        }
    }
}

// Opposing unit normals shorten the filtered mean. The Z plane keeps that shorter
// normal at the next mip, even though its filtered X and Y are neutral.
#test
{
    var image = Pixel.Image.create(2, 2, .RGBA8)
    let pixels: [16] u8 = [51, 128, 230, 255, 204, 128, 230, 255,
                           51, 128, 230, 255, 204, 128, 230, 255]
    Memory.copy(image.pixels.storage(), pixels.buffer, pixels.count)

    var cook = TextureCook.create(true, .Bc7, linearLight: false)
    cook.candidate = .Bc5
    let cooked = expect cook.cook(image)
    Swag.require(cooked.format == .Bc5 and cooked.levels.count == 2)
    let last = cooked.levels[1].toSlice()
    Swag.require(last.count == 24)
    Swag.require(last[0] == 128 and last[8] == 128 and last[16] == 230 and last[17] == 230)
}

// A BC5 source has only XY. Extend it before downsampling so opposite slopes
// still widen the specular lobe when their filtered XY is neutral.
#test
{
    var image = Pixel.Image.create(4, 4, .RGBA8)
    for i in 16
    {
        image.pixels[4 * i]     = i % 2 == 0 ? 51 : 204
        image.pixels[4 * i + 1] = 128
        image.pixels[4 * i + 3] = 255
    }

    let blocks = expect Pixel.CompressedTextureSource.encode(image, .BC5)
    let file   = storedBlocksFile(0x32495441, 4, 4, blocks.data())
    var context = Streaming.DecodeContext{input: file.toSlice()}
    var cook = TextureCook.create(false, .Bc7, linearLight: false)
    cook.candidate = .Bc5
    var cache: Cook.Cache
    let decoded = expect decodeCooked(ref context, cook, ref cache, null)
    let data = context.output.toSlice()[#sizeof(StreamedLevels) to]
    Swag.require(decoded.format == .Bc5 and data.count == 3 * 24)
    Swag.require(data[0 until 16] == blocks.data())
    for level in 3
    {
        let plane = data[level * 24 + 16 until (level + 1) * 24]
        Swag.require(plane[0] == plane[1] and plane[0] >= 229 and plane[0] <= 230)
    }

    Swag.require(data[48] == 128 and data[56] == 128)
}

// A failed Vulkan initialization leaves a normal CPU pack that a CPU renderer can read.
#test
{
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path  = Path.combine(directory, "color.png")
    let image = Pixel.Image.create(17, 9, .RGBA8)
    discard expect File.writeAllBytes(path, expect image.encode("color.png"))
    var scene = texturedSquare({})
    addImageFile(ref scene, path)

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let target = expect gpu.createTarget({width: 64, height: 64})
    defer gpu.destroyTarget(target)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())

    scope
    {
        var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
        expect renderer.upload(ref scene)
        renderer.imageStreaming!.cookDevice!.opened = true
        drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(r: *Renderer)->bool => r.imageStreamingStats().complete == 1)
        let texture = streamed(ref renderer, 0)
        let cache   = unwrap renderer.cookCache
        cache.waitPublications()
        Swag.require(texture.format == .Bc7 and not texture.cook.cpuKey.isEmpty())
        Swag.require(texture.cook.cpuKey != texture.cook.key)
        Swag.require(File.exists(cache.localPath(TextureCook.cooker(), texture.cook.cpuKey)))
        Swag.require(not File.exists(cache.localPath(TextureCook.cooker(), texture.cook.key)))
    }

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
    expect renderer.upload(ref scene)
    drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(r: *Renderer)->bool => r.imageStreamingStats().drawable == 1)
    let texture = streamed(ref renderer, 0)
    Swag.require(texture.pack != null and texture.format == .Bc7)
}

// Dirty records are written as runs of consecutive records, once each, and the whole array when
// it grows.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var array:  ElementArray
    defer array.release(gpu)
    var elements: [16] Vector4
    var dirty:    DirtyRecords
    dirty.markAll()
    expect dirty.write(gpu, ref array, elements, 2)
    Swag.require(array.count == 16 and dirty.isClean() and device.bufferWrites.isEmpty())

    dirty.mark(5)
    dirty.mark(1)
    dirty.mark(2)
    dirty.mark(2)
    dirty.mark(7)
    expect dirty.write(gpu, ref array, elements, 2)
    let writes = device.bufferWrites.toSlice()
    Swag.require(writes.count == 3 and dirty.isClean())
    Swag.require(writes[0].offset == 32 and writes[0].size == 64)
    Swag.require(writes[1].offset == 160 and writes[1].size == 32)
    Swag.require(writes[2].offset == 224 and writes[2].size == 32)

    expect dirty.write(gpu, ref array, elements, 2)
    Swag.require(device.bufferWrites.count == 3)
}

// A frame measures what each streamed image needs: the screen pixels one texture unit covers at
// the nearest point of the draws that read it, and their share of the screen. An image no draw
// reads stays unseen, and its levels rank after those of the visible one; the priority its
// caller gives scales its demand.
#test
{
    let first  = writeLevelsFile(0)
    let second = writeLevelsFile(1)
    defer
    {
        catch File.delete(first.toString())
        catch File.delete(second.toString())
    }

    var scene = texturedSquares(2, {})
    addImageFile(ref scene, first)
    addImageFile(ref scene, second)

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(ref device, {quality: .Reference})
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 8, height: 8})
    defer gpu.destroyTarget(target)

    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})

    // The square spans one texture unit over two units of length. Its corners
    // have the same depth as its center, with a larger scale off the optical axis.
    let pixels   = 4 / Math.tan(camera.verticalFov.radians * 0.5)
    let depth    = camera.distance
    let corner   = Math.sqrt(depth * depth + 2)
    let expected = Math.log2(pixels * corner / (depth * depth) / 0.5)
    let seen     = streamed(ref renderer, 0)
    let unseen   = streamed(ref renderer, 1)
    Swag.require(Math.abs(seen.demand - expected) < 1e-3)
    Swag.require(seen.coverage > 0 and seen.coverage <= 1)
    Swag.require(unseen.demand == UnseenDemand and unseen.coverage == 0)
    Swag.require(renderer.imageStreamingStats().visible == 1)

    drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => streamed(renderer, 0).levels.levelCount != 0 and streamed(renderer, 1).levels.levelCount != 0)
    let streaming = unwrap renderer.imageStreaming
    for level in seen.tailFirst
    {
        Swag.require(streaming.levelPriority(seen, level, 1) > streaming.levelPriority(unseen, level, 1))
    }

    Swag.require(streaming.levelPriority(seen, 1, 8) > streaming.levelPriority(seen, 0, 1))
    renderer.setImagePriority(1, 2)
    Swag.require(Math.abs(streaming.need(unseen) - (UnseenDemand + 1)) < 1e-6)
}

// Within a memory budget that holds both tails and one level zero, the image the camera sees
// gets its level zero and the other keeps its tail. When the camera turns to the other image,
// the first drops its level zero to make room, and gains it again when the camera comes back,
// its header read again. Each change writes only the material records that changed, and the
// tables of both passes then hold the records of the renderer.
#test
{
    let first  = writeLevelsFile(0)
    let second = writeLevelsFile(1)
    defer
    {
        catch File.delete(first.toString())
        catch File.delete(second.toString())
    }

    var scene = texturedSquares(2, {})
    addImageFile(ref scene, first)
    addImageFile(ref scene, second)

    var device: RecordingDevice
    let gpu:    IDevice = ref device
    var renderer        = expect Renderer.create(ref device, {quality: .Reference})
    renderer.settings.emissiveLights = true
    let budget = 2 * TailBytes + LevelBytes + 4096
    renderer.setImageMemoryBudget(budget)
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 8, height: 8})
    defer gpu.destroyTarget(target)

    // The first levels may arrive before the first frame creates the draw table, which then holds
    // them from its creation. Every later change has to be written.
    let uploaded = device.bufferWrites.count
    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    drawViewUntil(ref renderer, ref world, camera, target, budget, func(renderer: *Renderer)->bool => streamed(renderer, 0).stage == .Complete and streamed(renderer, 1).resident == 1)
    Swag.require(renderer.rayScene.uploaded and renderer.rayScene.materials.count == 3)
    checkMaterialTables(ref renderer, ref device)
    discard changedMaterialWrites(ref renderer, ref device, uploaded)
    var stats = renderer.imageStreamingStats()
    Swag.require(streamed(ref renderer, 1).target == 1 and stats.evicted == 0)
    Swag.require(stats.resident == 2 * TailBytes + LevelBytes and
                 stats.visible == 1 and
                 stats.visibleSettled == 1 and
                 stats.settled == 2)

    var turned = device.bufferWrites.count
    camera.fit(squareBounds(1))
    drawViewUntil(ref renderer, ref world, camera, target, budget, func(renderer: *Renderer)->bool => streamed(renderer, 1).stage == .Complete)
    checkMaterialTables(ref renderer, ref device)
    var writes = changedMaterialWrites(ref renderer, ref device, turned)
    Swag.require(writes[0] >= 1 and writes[1] >= 1)
    stats = renderer.imageStreamingStats()
    Swag.require(streamed(ref renderer, 0).resident == 1 and streamed(ref renderer, 0).stage == .Levels)
    Swag.require(stats.evicted == 1 and stats.resident == 2 * TailBytes + LevelBytes)

    turned = device.bufferWrites.count
    camera.fit(squareBounds(0))
    drawViewUntil(ref renderer, ref world, camera, target, budget, func(renderer: *Renderer)->bool => streamed(renderer, 0).stage == .Complete)
    checkMaterialTables(ref renderer, ref device)
    writes = changedMaterialWrites(ref renderer, ref device, turned)
    Swag.require(writes[0] >= 1 and writes[1] >= 1)
    stats = renderer.imageStreamingStats()
    Swag.require(streamed(ref renderer, 1).resident == 1)
    Swag.require(stats.evicted == 2 and stats.resident == 2 * TailBytes + LevelBytes)

    // The textures hold the levels their images keep.
    Swag.require(device.texture(renderer.colorTextures[0].id).levels == LevelsFileLevels)
    Swag.require(device.texture(renderer.colorTextures[1].id).levels == LevelsFileLevels - 1)
}

// A paused image whose smaller replacement is refused loses its texture, then reads its tail again while it stays paused, and
// nothing finer. Resumed during that read or after it, it gets its finer level back.
#test
{
    let file = writeLevelsFile(0)
    defer catch File.delete(file.toString())
    var scene = texturedSquares(1, {})
    addImageFile(ref scene, file)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(squareBounds(0))

    for resumed in [false, true]
    {
        var device: RecordingDevice
        let gpu:    IDevice = ref device
        var renderer        = expect Renderer.create(ref device, {quality: .Reference})
        let target          = expect gpu.createTarget({width: 8, height: 8})
        defer gpu.destroyTarget(target)
        expect renderer.upload(ref scene)
        drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => streamed(renderer, 0).stage == .Complete)

        let image = streamed(ref renderer, 0)
        renderer.setImagePriority(0, 0)
        renderer.setImageMemoryBudget(TailBytes)
        device.textureDenials = 1
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        Swag.require(device.textureDenials == 0 and image.residentBytes == 0 and image.recovering, "the refused downgrade kept its texture")
        if resumed
        {
            renderer.setImagePriority(0, 1)
            Swag.require(not image.recovering)
        }
        else
        {
            // Pausing it once more does not give up its tail.
            renderer.setImagePriority(0, 0)
            renderer.setImageMemoryBudget(Swag.U64.Max)
            drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => streamed(renderer, 0).residentBytes == TailBytes)
            Swag.require(image.stage == .Paused and image.resident == 1 and not image.recovering)
            for _ in 4
            {
                expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
            }

            Swag.require(image.resident == 1, "a paused image read a finer level")
            renderer.setImagePriority(0, 1)
        }

        renderer.setImageMemoryBudget(Swag.U64.Max)
        drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => streamed(renderer, 0).stage == .Complete)
    }
}

// A read of a fine level that fails keeps the levels an image holds and is tried again a few frames later; one that never
// succeeds stops after some attempts.
#test
{
    let file = writeLevelsFile(0)
    defer catch File.delete(file.toString())
    var scene = texturedSquares(1, {})
    addImageFile(ref scene, file)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    for fatal in [false, true]
    {
        var device: RecordingDevice
        let gpu:    IDevice = ref device
        var renderer        = expect Renderer.create(ref device, {quality: .Reference})
        renderer.setImageMemoryBudget(TailBytes)
        let target = expect gpu.createTarget({width: 8, height: 8})
        defer gpu.destroyTarget(target)
        expect renderer.upload(ref scene)
        drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => streamed(renderer, 0).residentBytes == TailBytes)

        let image     = streamed(ref renderer, 0)
        let streaming = unwrap renderer.imageStreaming
        var missing: Streaming.MemorySource
        image.readFailures = fatal ? ImageStreaming.ReadRetries : 0
        image.requests[0]  = streaming.loader.request({source: ref missing, resource: "none", size: 1})
        streaming.loader.waitFor(image.requests[0])
        renderer.setImageMemoryBudget(Swag.U64.Max)
        expect renderer.render(ref world, camera, target, {0, 0, 0, 1})
        Swag.require(image.resident == 1 and image.residentBytes == TailBytes, "the failed read took the resident levels")
        Swag.require(image.stage == (fatal ? StreamedStage.Failed : .Levels))
        if fatal
        {
            continue
        }

        Swag.require(image.readFailures == 1 and
                     image.readRetry > streaming.frame and
                     not image.requests[0].isValid())
        drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(renderer: *Renderer)->bool => streamed(renderer, 0).stage == .Complete)
        Swag.require(image.readFailures == 0)
    }
}

// Requires the material tables of the raster and traced passes to hold the renderer's records.
func checkMaterialTables(renderer: *Renderer, device: *RecordingDevice)
{
    func holds(device: *RecordingDevice, buffer: BufferHandle, records: [..] const Vector4)->bool
    {
        let bytes = device.contents[buffer.id - 1].toSlice()
        let size  = records.count * #sizeof(Vector4)
        return size <= bytes.count and Memory.compare(bytes.buffer, records.buffer, size) == 0
    }

    let table = renderer.materialBuffers[renderer.drawTableSlot].buffer
    Swag.require(holds(device, table, elementsOf(renderer.materialTable.toSlice())))
    Swag.require(holds(device, renderer.rayScene.materialArray.buffer, elementsOf(renderer.rayScene.materials.toSlice())))
}

// Counts the writes of the raster and traced material tables from write `first` on. Each covers
// one changed record, or two neighbors when both images changed in a frame: never the default
// material's record.
func changedMaterialWrites(renderer: *Renderer, device: *RecordingDevice, first: u64)->[2] u32
{
    let table  = renderer.materialBuffers[renderer.drawTableSlot].buffer.id
    let traced = renderer.rayScene.materialArray.buffer.id
    var result: #returntype
    for index in first until device.bufferWrites.count
    {
        let write = device.bufferWrites[index]
        if write.buffer == table
        {
            Swag.require(write.offset % #sizeof(Shading.MaterialConstants) == 0 and write.offset + write.size <= 2 * #sizeof(Shading.MaterialConstants))
            result[0] += 1
        }
        else if write.buffer == traced
        {
            Swag.require(write.offset % #sizeof(TracedMaterial) == 0 and write.offset + write.size <= 2 * #sizeof(TracedMaterial))
            result[1] += 1
        }
    }

    return result
}

// Color and data copies share one upload budget. Both passes read the new descriptor only after
// both copies are ready, including the traced material reading the same slots.
#test
{
    let first  = writeLevelsFile(0)
    let second = writeLevelsFile(1)
    defer
    {
        catch File.delete(first.toString())
        catch File.delete(second.toString())
    }

    var scene = texturedSquares(2, {})
    addImageFile(ref scene, first)
    addImageFile(ref scene, second)
    scene.materials[0].setTexture(.Normal, {texture: 0})
    scene.materials[1].setTexture(.Normal, {texture: 1})

    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference})
    renderer.settings.emissiveLights = true
    renderer.setImageMemoryBudget(4 * TailBytes)
    renderer.setImageUploadBudget(2 * (TailBytes + #sizeof(StreamedLevels)))
    expect renderer.upload(ref scene)

    let streaming = unwrap renderer.imageStreaming
    let color     = renderer.colorEntries[0].index
    let data      = renderer.dataEntries[0].index
    let waiting   = renderer.colorEntries[1].index
    Swag.require(renderer.rayScene.uploaded)
    Swag.require(renderer.rayScene.materials[0].textures[0] == color)
    Swag.require(renderer.rayScene.materials[0].textures[2] == data)

    // The levels are read once a pass has seen their header, and a pass that finds the planner still at
    // work publishes nothing: pass until an image arrives, however long the loader and the planner take.
    Threading.waitUntil("the first image is published", func|renderer = ref renderer, streaming|()->bool
    {
        waitForStreamLoader(ref streaming.loader)
        expect renderer.pumpImages()
        return streaming.changes != 0
    })

    Swag.require(streaming.changes == 1 and streaming.residentBytes == 2 * TailBytes)
    Swag.require(renderer.colorEntries[0].index != color and renderer.dataEntries[0].index != data)
    Swag.require(renderer.colorEntries[1].index == waiting)
    Swag.require(renderer.rayScene.materials[0].textures[0] == renderer.colorEntries[0].index)
    Swag.require(renderer.rayScene.materials[0].textures[2] == renderer.dataEntries[0].index)
    Swag.require(renderer.materialTable[0].maps[cast(u32, TextureSlot.Normal)].x == renderer.dataEntries[0].index)

    Threading.waitUntil("the second image is published", func|renderer = ref renderer, streaming|()->bool
    {
        expect renderer.pumpImages()
        return streaming.changes >= 2
    })

    Swag.require(streaming.changes == 2 and streaming.residentBytes == 4 * TailBytes)
    Swag.require(renderer.colorEntries[1].index != waiting)
}

// An eviction exposes the next level of the same image to the heap. Equal levels are dropped
// oldest first, and equal ages keep stable image order.
#test
{
    var streaming: ImageStreaming
    for frame, index in [2_u64, 1, 2]
    {
        streaming.images.add(StreamedImage{stage: .Complete, colorUse: true, format: .Rgba8,
                                           levels: {width: LevelsFileSide, height: LevelsFileSide, levelCount: LevelsFileLevels},
                                           tailFirst: 2, raisedFrame: frame})
        streaming.active.add(cast(u32, index))
    }

    streaming.plan(0)
    streaming.planDrops(LevelBytes + 1)
    Swag.require(streaming.images[0].dropTo == 1 and
                 streaming.images[1].dropTo == 1 and
                 streaming.images[2].dropTo == 0)

    streaming.plan(0)
    streaming.planDrops(3 * LevelBytes + 1)
    Swag.require(streaming.images[0].dropTo == 1 and
                 streaming.images[1].dropTo == 2 and
                 streaming.images[2].dropTo == 1)
}

// Already resident bytes above the new budget have first claim on the evictable bytes, even
// when a finer level is ready and the plan had room for its estimated size.
#test
{
    let head = StreamedLevels{.Rgba8, LevelsFileSide, LevelsFileSide, 1}
    var source: Streaming.MemorySource
    source.add("level", Swag.makeSlice(cast([*] const u8, cast(*const void, ref head)), #sizeof(StreamedLevels)))
    var streaming: ImageStreaming
    streaming.loader = Streaming.Loader.create({})
    let request = streaming.loader.request({source: ref source, resource: "level", size: #sizeof(StreamedLevels)})
    Swag.require(streaming.loader.state(request) == .Ready)

    let levels = LevelIndex{width: LevelsFileSide, height: LevelsFileSide, levelCount: LevelsFileLevels}
    var ready  = StreamedImage{stage: .Levels, colorUse: true, levels: levels, tailFirst: 1, resident: 1, target: 0}
    ready.requests.resize(LevelsFileLevels)
    ready.requests[0] = request
    streaming.images.add(#move ready)
    streaming.active.add(0)
    streaming.residentBytes = 2 * TailBytes + LevelBytes
    streaming.evictable     = LevelBytes
    let needed = streaming.planRaises(Swag.U64.Max, streaming.residentBytes - 1)
    Swag.require(needed == 1 and streaming.raises.isEmpty())
}

// A visible mip tail takes the only upload slot even if an earlier whole image is ready.
#test
{
    let whole = StreamedLevels{.Rgba8, 1, 1, 0}
    let mip   = StreamedLevels{.Rgba8, 1, 1, 1}
    let pixel:  [4] u8 = [255, 255, 255, 255]
    var source: Streaming.MemorySource
    var bytes:  Array!{u8}
    bytes.add(Swag.makeSlice(cast([*] const u8, cast(*const void, ref whole)), #sizeof(StreamedLevels)))
    bytes.add(pixel)
    source.add("whole", bytes.toSlice())
    bytes.clear()
    bytes.add(Swag.makeSlice(cast([*] const u8, cast(*const void, ref mip)), #sizeof(StreamedLevels)))
    bytes.add(pixel)
    source.add("tail", bytes.toSlice())

    var streaming: ImageStreaming
    streaming.loader = Streaming.Loader.create({})
    let wholeRequest = streaming.loader.request({source: ref source, resource: "whole", size: bytes.count})
    let tailRequest  = streaming.loader.request({source: ref source, resource: "tail", size: bytes.count})
    Swag.require(streaming.loader.state(wholeRequest) == .Ready and streaming.loader.state(tailRequest) == .Ready)
    streaming.images.add(StreamedImage{stage: .Whole, whole: wholeRequest, colorUse: true})
    var visible = StreamedImage{stage: .Levels, levels: {width: 1, height: 1, levelCount: 1}, resident: 1, colorUse: true, demand: 8}
    visible.requests.add(tailRequest)
    streaming.images.add(#move visible)
    streaming.active.add(0)
    streaming.active.add(1)

    discard streaming.planRaises(4, 8)
    Swag.require(streaming.raises.count == 2 and streaming.raises[0].image == 1 and
                 streaming.raises[1].image == 0 and streaming.raises[1].fallback)

    // After a turn, a broad visible tail beats a tiny, highly magnified whole image.
    streaming.images[0].demand   = MaxDemand
    streaming.images[0].coverage = 0.01
    streaming.images[1].coverage = 0.75
    discard streaming.planRaises(1, 8)
    Swag.require(streaming.raises.count == 1 and streaming.raises[0].image == 1)

    // Reconsider deferred uploads with the next frame's coverage and caller weights.
    streaming.images[0].priority = 100
    discard streaming.planRaises(4, 8)
    Swag.require(streaming.raises.count == 2 and streaming.raises[0].image == 0 and
                 streaming.raises[1].image == 1 and streaming.raises[1].fallback)
    streaming.images[0].priority = 1
    streaming.images[0].demand   = UnseenDemand
    streaming.images[0].coverage = 0

    // The finer level of this same image still competes on its own priority.
    let image = ref streaming.images[1]
    image.levels    = {width: 2, height: 2, levelCount: 2}
    image.resident  = 2
    image.tailFirst = 1
    image.requests.add(tailRequest)
    image.requests[0] = streaming.loader.request({source: ref source, resource: "tail", size: bytes.count})
    discard streaming.planRaises(8, 24)
    Swag.require(streaming.raises.count == 2 and
                 streaming.raises[0].image == 1 and
                 streaming.raises[0].first == 1 and
                 streaming.raises[1].image == 0)
}

// Exercise every pair of byte values, varying the other two samples
// independently across channels. Compare with scalar halfway rounding.
#test
{
    var image = Pixel.Image.create(512, 512, .RGBA8)
    for y in 256
    {
        for x in 256
        {
            let at = (y * 2 * 512 + x * 2) * 4
            for channel in 4
            {
                image.pixels[at + channel]        = cast(u8, x)
                image.pixels[at + 4 + channel]    = cast(u8, y)
                image.pixels[at + 2048 + channel] = cast(u8, (x * channel) & 255)
                image.pixels[at + 2052 + channel] = cast(u8, (y + 73 * channel) & 255)
            }
        }
    }

    let curve  = SrgbCurve.create()
    let result = halve(ref image, ref curve, true)
    for y in 256
    {
        for x in 256
        {
            let at = (y * 2 * 512 + x * 2) * 4
            for channel in 3
            {
                let i   = at + channel
                let sum = curve.toLinear[image.pixels[i]] + curve.toLinear[image.pixels[i + 4]] +
                          curve.toLinear[image.pixels[i + 2048]] + curve.toLinear[image.pixels[i + 2052]]
                let expected = curve.toCode[cast(u64, Math.round(sum * 1024))]
                Swag.require(result.pixels[(y * 256 + x) * 4 + channel] == expected)
            }
        }
    }
}

// Check the last pixel of each complete alpha batch, the first of the
// next batch, the partial SIMD batch and the scalar tail.
#test
{
    var cook = TextureCook.create(true, .Bc7, linearLight: false)
    cook.candidate = .Bc1
    var image = Pixel.Image.create(529, 1, .RGBA8)
    Memory.set(image.pixels.storage(), 255, image.pixels.count)
    for pixel in [255_u32, 256, 511, 512, 527, 528]
    {
        image.pixels[pixel * 4 + 3] = 254
        let changed = expect cook.cook(image)
        Swag.require(changed.format == .Bc7)
        image.pixels[pixel * 4 + 3] = 255
    }

    let opaque = expect cook.cook(image)
    Swag.require(opaque.format == .Bc1)
}

// A freshly cooked chain and a cached range must deliver identical
// largest-first bytes, including the separate normal Z plane.
#test
{
    var image = Pixel.Image.create(37, 19, .RGBA8)
    for ref byte, index in image.pixels
    {
        deref byte = cast(u8, (index * 53) & 255)
    }

    for format in [TextureFormat.Rgba8, TextureFormat.Bc5]
    {
        let cook   = TextureCook.create(true, format, linearLight: false)
        let cooked = expect cook.cook(image)
        Swag.require(cooked.format == format)
        var fresh, packed: Array!{u8}
        deliverCookedTexture(ref fresh, cooked)
        var tail: Array!{u8}
        deliverCookedTexture(ref tail, cooked, 2)
        let head = readLevelsHeader(tail.toSlice())
        Swag.require(head.sourceFirst == 2 and head.width == 9 and head.height == 4)
        Swag.require(head.levels + 2 == cooked.levels.count)
        let start = #sizeof(StreamedLevels) + cooked.levels[0].count + cooked.levels[1].count
        Swag.require(tail.toSlice()[#sizeof(StreamedLevels) to] == fresh.toSlice()[start to])
        for index in cooked.levels.count
        {
            packed.add(cooked.levels[cooked.levels.count - 1 - index].toSlice())
        }

        let job = CookedLevelDecode{0, cast(u32, cooked.levels.count), format, 37, 19}
        var ctx = Streaming.DecodeContext{input: packed.toSlice()}
        expect decodeCookedLevels(ref ctx, job)
        Swag.require(ctx.output.toSlice() == fresh.toSlice())
        var offset = cast(u64, #sizeof(StreamedLevels))
        for level in cooked.levels
        {
            Swag.require(fresh.toSlice()[offset until offset + level.count] == level.toSlice())
            offset += level.count
        }

        Swag.require(offset == fresh.count)
    }
}

// A mixed-role cook shares base bytes and packs each odd-sized reduced level exactly as the
// independent color and data cooks do. The staged read preserves both streams and their order.
#test
{
    var image = Pixel.Image.create(131, 9, .RGBA8)
    for ref byte, index in image.pixels
    {
        deref byte = cast(u8, (index * 53) & 255)
    }

    let data = TextureCook.create(true, .Rgba8, linearLight: false)
    let color = TextureCook.create(true, .Rgba8, linearLight: true)
    var mixed = data
    mixed.splitColor = true
    let digests = [Hash.Md5.compute(image.pixels.toSlice())]
    let mixedKey = mixed.recipe("", 0, 0).sourceKey(digests, [])
    Swag.require(mixedKey != data.recipe("", 0, 0).sourceKey(digests, []))
    Swag.require(mixedKey != color.recipe("", 0, 0).sourceKey(digests, []))

    let dataMips = expect data.cook(image)
    let colorMips = expect color.cook(image)
    let mixedMips = expect mixed.cook(image)
    Swag.require(mixedMips.levels[0].toSlice() == dataMips.levels[0].toSlice())
    Swag.require(mixedMips.levels[0].toSlice() == colorMips.levels[0].toSlice())
    Swag.require(mixedMips.colorFirst == 1 and mixedMips.levels.count == dataMips.levels.count)
    var packed: Array!{u8}
    for index in reversed(mixedMips.levels.count - 1)
    {
        let level = index + 1
        let bytes = mixedMips.levels[level].toSlice()
        let size = dataMips.levels[level].count
        Swag.require(bytes.count == 2 * size)
        Swag.require(bytes[0 until size] == dataMips.levels[level].toSlice())
        Swag.require(bytes[size until bytes.count] == colorMips.levels[level].toSlice())
        packed.add(bytes)
    }

    let count = cast(u32, mixedMips.levels.count) - 1
    let job = CookedLevelDecode{1, count, .Rgba8, 131, 9, splitColor: true}
    var context = Streaming.DecodeContext{input: packed.toSlice()}
    expect decodeCookedLevels(ref context, job)
    let header = readLevelsHeader(context.output.toSlice())
    Swag.require(header.colorFirst == 0 and header.width == 65 and header.height == 4 and header.levels == count)
    var offset = cast(u64, #sizeof(StreamedLevels))
    for level in mixedMips.levels.toSlice()[1 until mixedMips.levels.count]
    {
        Swag.require(context.output.toSlice()[offset until offset + level.count] == level.toSlice())
        offset += level.count
    }

    Swag.require(offset == context.output.count)
}

// The device admits mapped reads from the front. A camera turn must reorder the
// candidates before that cap, even when a background tail is first in the catalog.
#test
{
    let planner   = Memory.new!{ImagePlanner}()
    var streaming = ImageStreaming{planner: planner, viewDemandOnly: true, imageCount: 4}
    planner.planning = true
    streaming.loader = Streaming.Loader.create({})
    for demand, index in [UnseenDemand, 9_f32, 11_f32, 8_f32]
    {
        var image = StreamedImage{stage: .Levels, levels: {width: 256, height: 256, levelCount: 2},
                                  colorUse: true, formatKnown: true, format: .Rgba8, demand: demand,
                                  resident: index == 0 or index == 3 ? 2 : 1, tailFirst: 1}
        image.requests.resize(2)
        image.mapped.resize(2)
        streaming.images.add(#move image)
        streaming.active.add(cast(u32, index))
    }

    streaming.prepareReads(Swag.U64.Max)
    Swag.require(planner.mapped.count == 4 and
                 planner.mapped[0] == 3 and
                 planner.mapped[1] == 2 and
                 planner.mapped[2] == 1 and
                 planner.mapped[3] == 0)

    let stats = streaming.readStats()
    Swag.require(stats.visible == 3 and stats.visibleMissing == 1 and stats.visibleCoarse == 2)

    planner.mapped.clear()
    streaming.images[1].demand = 12
    streaming.images[3].demand = UnseenDemand
    streaming.prepareReads(Swag.U64.Max)
    Swag.require(planner.mapped.count == 4 and planner.mapped[0] == 1 and planner.mapped[1] == 2)
}

// The last texel occupies a fifth of the level, along either axis.
#test
{
    for vertical in [false, true]
    {
        var image = Pixel.Image.create(vertical ? 1 : 5, vertical ? 5 : 1, .RGBA8)
        for ref byte, index in image.pixels
        {
            deref byte = index >= 16 ? 255 : 0
        }

        let first = halve(ref image, null)
        let last  = halve(ref first, null)
        for channel in 4
        {
            Swag.require(first.pixels[channel] == 0 and first.pixels[4 + channel] == 102)
            Swag.require(last.pixels[channel] == 51)
        }
    }
}

// A temporary CPU reservation can buy the tail without publishing a reduced
// chain. Below the decode footprint only the retry requirement is delivered.
#test
{
    var image = Pixel.Image.create(256, 256, .RGBA8)
    image.fill(Pixel.Color.fromRgb(255, 0, 0))
    let encoded = expect image.encode("texture.bmp")
    let bytes = encoded.toArray()
    let digests: [1] Hash.Md5.Digest = [Hash.Md5.compute(bytes.toSlice())]
    var cook = TextureCook.create(true, .Rgba8, linearLight: true)
    cook.key = cook.recipe("", 0, 0).sourceKey(digests, [])
    let directory = CookDirectory.create("temporary-texture")
    let tiers: [1] Cook.Tier = [{path: directory.path.toString()}]
    // A competing source can be waiting for this input's staging space.
    // Deliver a retry receipt without blocking the loader on that source.
    scope
    {
        let budget = bytes.count * 2 + 256 * 256 * 32
        var cache: Cook.Cache
        cache.open({tiers: tiers, cookMemoryBudget: budget})
        var competing = cache.reserveCookMemory(budget)
        Swag.require(competing.hasValue() and Cook.availableCookMemory(budget) == 0)
        var context = Streaming.DecodeContext{input: bytes.toSlice()}
        var log: ViewActivityLog
        reportViewCook(ref log, .Textures, .Queued)
        reportViewCook(ref log, .Textures, .Started)
        reportViewCook(ref log, .Textures, .Queued)
        discard expect decodeCooked(ref context, cook, ref cache, null, activity: ref log)
        let counts = log.cooks[cast(u32, ViewCook.Textures)]
        Swag.require(counts.queued == 0 and counts.cooking == 1 and not counts.failed and not counts.cooked)
        Swag.require(not log.pending)
        let head = readLevelsHeader(context.output.toSlice())
        Swag.require(not context.retryMemory and not head.width and head.retryBytes != 0)
        competing = {}
        Swag.require(Cook.availableCookMemory(budget) >= head.retryBytes)
    }

    for stride in [20_u64, 24_u64, 32_u64]
    {
        var cache: Cook.Cache
        cache.open({tiers: tiers, cookMemoryBudget: bytes.count * 2 + 256 * 256 * stride})
        var context = Streaming.DecodeContext{input: bytes.toSlice()}
        let result = expect decodeCooked(ref context, cook, ref cache, null)
        let head = readLevelsHeader(context.output.toSlice())
        Swag.require(head.width == (stride < 24 ? 0 : 128))
        Swag.require(result.partial == (stride == 24))
        Swag.require((head.retryBytes != 0) == (stride < 32))
        cache.waitPublications()
        Swag.require(cache.lookup(TextureCook.cooker(), cook.key).isHit() == (stride == 32))
    }
}

// A texture bigger than the cache publishes a temporary smaller chain. A new
// load with storage available cooks and caches the original full-resolution key.
#test
{
    var image = Pixel.Image.create(64, 64, .RGBA8)
    image.fill(Pixel.Color.fromRgb(255, 0, 0))
    let encoded = expect image.encode("texture.bmp")
    let bytes = encoded.toArray()
    let digests: [1] Hash.Md5.Digest = [Hash.Md5.compute(bytes.toSlice())]
    var cook = TextureCook.create(true, .Rgba8, linearLight: true)
    cook.key = cook.recipe("", 0, 0).sourceKey(digests, [])

    let directory = CookDirectory.create("limited-texture")
    let tiers: [1] Cook.Tier = [{path: directory.path.toString()}]
    for limited in [true, false]
    {
        var cache: Cook.Cache
        cache.open({tiers: tiers, localBudget: limited ? 4096_u64 : 262144_u64})
        var files: Streaming.MemorySource
        files.add("texture", bytes.toSlice())
        var loader = Streaming.Loader.create({manual: true})
        let owner = ref cache
        let load = loader.request({source: ref files, resource: "texture", size: bytes.count,
                                   parameters: cook.decodeParameters(),
                                   decode: func|owner|(context: *Streaming.DecodeContext) fail
                                   {
                                       discard try decodeCooked(context, TextureCook.fromDecode(context), owner, null)
                                   }})
        loader.waitFor(load)
        Swag.require(loader.state(load) == .Ready, loader.error(load))
        let data = loader.data(load)
        var head: StreamedLevels
        Swag.require(data.count >= #sizeof(StreamedLevels))
        Memory.copy(ref head, data.buffer, #sizeof(StreamedLevels))
        Swag.require(head.width == (limited ? 32 : 64) and head.height == head.width)
        cache.waitPublications()
        Swag.require(cache.lookup(TextureCook.cooker(), cook.key).isHit() == not limited)
        Swag.require(cache.stats().textureCacheLimited == (limited ? 1 : 0))
        loader.release(load)
    }
}

// A mesh uses the space of the newest optional mip before evicting older cache entries.
// A new activation keeps drawing the smaller mips under pressure and repairs only mip zero
// when the cache has space again.
#test
{
    const Budget = 128 * 1024_u64
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path = Path.combine(directory, "mip-zero.png")
    var image = Pixel.Image.create(64, 64, .RGBA8)
    image.fill(Pixel.Color.fromRgb(35, 91, 177))
    discard expect File.writeAllBytes(path, expect image.encode("mip-zero.png"))
    var scene = texturedSquare({})
    addImageFile(ref scene, path)

    var recorded: RecordingDevice
    let device: IDevice = ref recorded
    let target = expect device.createTarget({width: 64, height: 64})
    defer device.destroyTarget(target)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    var renderer = expect Renderer.create(device, {quality: .Reference, cook: {directory: directory, environments: false, localBudget: Budget, racyWindow: 0}})
    let cache = unwrap renderer.cookCache
    let older = "previous-scene.swagpack"
    var olderBytes: [8192] u8
    Swag.require(cache.putLocal(older, olderBytes) == .Committed)
    expect renderer.upload(ref scene)
    drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(r: *Renderer)->bool => r.imageStreamingStats().drawable == 1)
    cache.waitPublications()

    // A machine with a GPU looks up a second key, and the image keeps both until its pack is mounted: the
    // processor encodes a texture this small.
    let cooked   = ref streamed(ref renderer, 0).cook
    let key      = cooked.cpuKey.isEmpty() ? cooked.key : cooked.cpuKey
    let tail     = cache.localPath(TextureCook.cooker(), key)
    let detail   = cache.localPath(TextureCook.mip0Cooker(), key)
    let tailData = expect File.readAllBytes(tail)
    let mipData  = expect File.readAllBytes(detail)
    const Room = 1024_u64
    const MeshName = "prism-mesh-pressure.swagpack"
    var mesh: Array!{u8}
    mesh.resize(Budget - tailData.count - olderBytes.count - Room)
    Swag.require(cache.putLocal(MeshName, mesh.toSlice()) == .Committed)
    Swag.require(not File.exists(detail) and File.exists(tail))
    Swag.require(File.exists(Path.combine(directory, older)))

    renderer.setImageStreamingActive(0, false)
    renderer.setImageStreamingActive(0, true)
    let refused = cache.stats().localCacheFull
    drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(r: *Renderer)->bool
    {
        let texture = streamed(r, 0)
        return texture.resident == 1 and
               not texture.hasMip0Work() and
               r.imageStreamingStats().drawable == 1
    })
    Swag.require(streamed(ref renderer, 0).pack != null and not File.exists(detail))
    Swag.require(cache.stats().localCacheFull == refused + 1 and cache.stats().textureCacheLimited == 1)
    Swag.require(File.exists(Path.combine(directory, MeshName)))

    // Free space and reactivate the same image. The original tail is still reused.
    let published = cache.stats().published
    expect File.delete(Path.combine(directory, MeshName))
    renderer.setImageStreamingActive(0, false)
    renderer.setImageStreamingActive(0, true)
    drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(r: *Renderer)->bool => streamed(r, 0).mip0Pack != null)
    Swag.require(cache.stats().published == published + 1)
    Swag.require((expect File.readAllBytes(tail)).toSlice() == tailData.toSlice())
    Swag.require((expect File.readAllBytes(detail)).toSlice() == mipData.toSlice())
}

// A whole decoded image consumes fixed storage until its source is deactivated.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    let directory = cookDirectory()
    defer catch Directory.delete(directory, true)
    let path = Path.combine(directory, "whole.png")
    let pixels = checkerAlpha(17, 4)
    discard expect File.writeAllBytes(path.toString(), expect pixels.encode("whole.png"))
    var scene = texturedSquare({})
    addImageFile(ref scene, path)

    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    expect renderer.upload(ref scene)
    let target = expect gpu.createTarget({width: 32, height: 32})
    defer gpu.destroyTarget(target)
    var world: RenderWorld
    world.extract(ref scene)
    var camera: OrbitCamera
    camera.fit(scene.bounds())
    drawViewUntil(ref renderer, ref world, camera, target, Swag.U64.Max, func(r: *Renderer)->bool => r.imageStreamingStats().complete == 1)

    renderer.followDeviceMemory(settle: false)
    let bytes = renderer.imageStreamingStats().resident
    let resident = renderer.memoryReport()
    Swag.require(bytes > 0 and resident.imageFixed == bytes and resident.budgetBase.image == bytes)

    renderer.setImageStreamingActive(0, false)
    renderer.followDeviceMemory(settle: false)
    let released = renderer.memoryReport()
    Swag.require(released.imageResident == 0 and released.imageFixed == 0 and released.budgetBase.image == 0)
}

// A renderer without a streaming thread also stops asking for service once its images and meshes hold what they need, and asks
// again when a budget or a priority changes.
#test
{
    var device: RecordingDevice
    let gpu:    IDevice = ref device
    let directory       = cookDirectory()
    defer catch Directory.delete(directory, true)
    var files    = documentFiles()
    let document = writeSpheresDocument(ref files, 1, 1)
    var scene    = expect Scene.load(document.toString(), {deferMeshBuffers: true})
    let path     = writeLevelsFile()
    defer catch File.delete(path.toString())
    let size = expect File.info(path.toString())
    scene.images.add(Pixel.Image{})
    scene.imageFiles.add(ImageFile{path, 0, size.size})
    scene.samplers.add({mipmapFilter: .Linear})
    scene.textures.add({image: 0, sampler: 0})
    if scene.materials.isEmpty()
    {
        scene.materials.add({})
        scene.meshes[0].primitives[0].material = 0
    }

    scene.materials[0].setTexture(.BaseColor, {texture: 0})
    scene.materials[0].setTexture(.ShaderColor0, {texture: 0})
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {directory: directory, racyWindow: 0}})
    expect renderer.upload(ref scene)

    // A mesh pack is written in the background, and streaming acknowledges it in a later step, so
    // the loaders being idle does not say that the streaming is done: step it until it is.
    func settle(renderer: *Renderer)
    {
        Threading.waitUntil("the streaming settles", func|renderer|()->bool
        {
            discard Swag.drainWork()
            return not (expect renderer.serviceStreaming())
        })

        Swag.require(not renderer.streamingNeedsService() and not (expect renderer.serviceStreaming()))
    }

    Swag.require(renderer.imageStreaming != null, "no image streams")
    Swag.require(renderer.meshStreaming != null, "no mesh streams")
    settle(ref renderer)
    Swag.require(renderer.imageStreamingStats().complete == 1)
    let record = ref renderer.materialTable[0]
    let base = cast(u32, TextureSlot.BaseColor)
    let shader = cast(u32, TextureSlot.ShaderColor0)
    Swag.require(record.maps[base].x != 0 and Swag.vecAll(record.maps[shader] == record.maps[base]))
    let mesh = ref (unwrap renderer.meshStreaming).meshes[0]
    Swag.require(mesh.whole or mesh.resident < mesh.levels.count)

    renderer.setImageMemoryBudget(TailBytes)
    Swag.require(renderer.streamingNeedsService())
    settle(ref renderer)
    Swag.require((unwrap renderer.imageStreaming).residentBytes <= TailBytes)

    renderer.setImageMemoryBudget(TailBytes + LevelBytes)
    settle(ref renderer)
    Swag.require((unwrap renderer.imageStreaming).residentBytes == TailBytes + LevelBytes)
}

// A whole replacement releases its old tail at publication, while the nearby
// image's fine mip still needs its full upload allowance.
#test
{
    const TailBytes   = 20_u64    // 2x2 and 1x1 RGBA8 levels.
    const DetailBytes = 64_u64    // A 4x4 RGBA8 level.
    const FullBytes   = TailBytes + DetailBytes
    let whole = StreamedLevels{.Rgba8, 4, 4, 3}
    let mip   = StreamedLevels{.Rgba8, 4, 4, 1}
    var source: Streaming.MemorySource
    var bytes: Array!{u8}
    bytes.add(Swag.makeSlice(cast([*] const u8, cast(*const void, ref whole)), #sizeof(StreamedLevels)))
    bytes.resize(bytes.count + FullBytes)
    source.add("repaired chain", bytes.toSlice())
    bytes.clear()
    bytes.add(Swag.makeSlice(cast([*] const u8, cast(*const void, ref mip)), #sizeof(StreamedLevels)))
    bytes.resize(bytes.count + DetailBytes)
    source.add("other fine mip", bytes.toSlice())

    var streaming: ImageStreaming
    streaming.loader = Streaming.Loader.create({})
    let repair = streaming.loader.request({source: ref source, resource: "repaired chain", size: #sizeof(StreamedLevels) + FullBytes})
    let detail = streaming.loader.request({source: ref source, resource: "other fine mip", size: #sizeof(StreamedLevels) + DetailBytes})
    streaming.loader.waitFor(repair)
    streaming.loader.waitFor(detail)
    var replacement = StreamedImage{stage: .Whole, whole: repair, colorUse: true, residentBytes: TailBytes, demand: 8, coverage: 1}
    var other = StreamedImage{stage: .Levels, colorUse: true, levels: {width: 4, height: 4, levelCount: 3}, tailFirst: 1,
                             resident: 1, residentBytes: TailBytes, target: 0, format: .Rgba8, formatKnown: true, demand: 3}
    other.requests.resize(3)
    other.requests[0] = detail
    streaming.images.add(#move replacement)
    streaming.images.add(#move other)
    streaming.active.add(0)
    streaming.active.add(1)
    streaming.residentBytes = TailBytes * 2

    let needed = streaming.planRaises(Swag.U64.Max, FullBytes + TailBytes)
    Swag.require(needed == 0 and streaming.raises.count == 1 and streaming.raises[0].image == 0,
                 "the logical plan still charges the tail that the whole replacement releases")
    let shortage = streaming.planRaises(Swag.U64.Max, FullBytes + TailBytes - 1)
    Swag.require(shortage == 1, "the plan must report an actual byte of excess residency")
    let combined = streaming.planRaises(FullBytes + DetailBytes, FullBytes * 2)
    Swag.require(combined == 0 and streaming.raises.count == 2, "the second image's fine mip fits after the swap")
    discard streaming.planRaises(FullBytes + DetailBytes - 1, FullBytes * 2)
    Swag.require(streaming.raises.count == 1, "the replacement must still upload every byte of its new chain")
}

// A refused whole image must leave the upload allowance available to a ready tail.
#test
{
    var files = documentFiles()
    var pixel = Pixel.Image.create(512, 512, .RGBA8)
    pixel.fill(Pixel.Color.fromRgb(255, 0, 0))
    var encoded = expect pixel.encode("whole.png")
    encoded.makeLinear()
    let whole = files.write("whole.png", unwrap encoded.toSlice())
    let tail = writeLevelsFile()
    defer catch File.delete(tail.toString())
    var scene = texturedSquares(2, {})
    addImageFile(ref scene, whole)
    addImageFile(ref scene, tail)

    var device: RecordingDevice
    var renderer = expect Renderer.create(ref device, {quality: .Reference, cook: {enabled: false}})
    renderer.setImageUploadBudget(TailBytes)
    expect renderer.upload(ref scene)
    let images = unwrap renderer.imageStreaming
    waitForStreamLoader(ref images.loader)
    images.prepareReads(Swag.U64.Max)
    waitForStreamLoader(ref images.loader)
    let large = ref images.images[0]
    let small = ref images.images[1]
    Swag.require(images.loader.state(large.whole) == .Ready and images.loader.state(small.requests[small.tailFirst]) == .Ready)
    large.demand = 8
    large.coverage = 1
    small.demand = 8
    small.coverage = 0.25
    device.textureDenials = 1
    expect renderer.pumpImages()
    Console.printf("refused whole: % remaining refusals, % small mip, % changed images\n",
                   device.textureDenials, small.resident, images.changes)
    Swag.require(device.textureDenials == 0 and large.stage == .Whole)
    Swag.require(small.resident == small.tailFirst and images.changes == 1)

    expect renderer.pumpImages()
    Swag.require(large.stage == .Complete and images.changes == 2,
                 "the first successful upload may still exceed its allowance")
}

// Two views need different mip tails. If the device refuses the second tail,
// idle service keeps the first bound and reuses the already read second tail.
#test
{
    var scene = texturedSquares(2, {})
    for tint in [0_u32, 1]
    {
        let path = writeLevelsFile(tint)
        addImageFile(ref scene, path)
    }

    defer
    {
        for file in scene.imageFiles
        {
            catch File.delete(file.path.toString())
        }
    }

    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, streamOnUpload: false, cook: {enabled: false}})
    renderer.settings.shadows.enabled = false
    renderer.setImageMemoryBudget(TailBytes)
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    var views: [2] RenderView
    for ref view, index in views
    {
        view.view = renderer.createView()
        view.target = expect gpu.createTarget({width: 32, height: 32})
        view.camera.fit(squareBounds(cast(u32, index)))
        view.settings = renderer.settings
    }

    defer
    {
        for view in views
        {
            gpu.destroyTarget(view.target)
        }
    }

    renderer.setImageStreamingActive(0, true)
    expect renderer.renderViews(ref world, views)
    let first  = streamed(ref renderer, 0)
    let second = streamed(ref renderer, 1)
    Threading.waitUntil("the first camera receives its tail", func|renderer = ref renderer, first|()->bool
    {
        discard expect renderer.serviceStreaming()
        return first.residentBytes == TailBytes
    })
    let original = renderer.colorTextures[0]

    renderer.setImageStreamingActive(1, true)
    device.textureDenials = 64
    expect renderer.renderViews(ref world, views)
    Swag.require(first.demand != UnseenDemand and second.demand != UnseenDemand)
    let images = unwrap renderer.imageStreaming
    Threading.waitUntil("the second camera's tail is ready for upload", func|renderer = ref renderer, images, second, device = ref device|()->bool
    {
        discard expect renderer.serviceStreaming()
        return device.textureDenials < 64 and second.tailFirst < second.requests.count and
               images.loader.state(second.requests[second.tailFirst]) == .Ready
    })

    let remaining = device.textureDenials
    let read = images.loader.stats().bytesRead
    for _ in 24
    {
        Swag.require(expect renderer.serviceStreaming(), "the pending base still needs service")
    }

    let denied = remaining - device.textureDenials
    Console.printf("impossible tail floor: % denials in 24 service passes, % repeated read bytes\n", denied, images.loader.stats().bytesRead - read)
    Swag.require(denied > 0 and denied <= 6, "a refused tail retries with intervening service passes")
    Swag.require(not renderer.isStreamingSettled() and images.loader.stats().bytesRead == read)
    Swag.require(renderer.colorTextures[0].id == original.id and first.residentBytes == TailBytes and second.residentBytes == 0)
    Swag.require(renderer.imageStreamingStats().budgetDeficit == TailBytes)

    device.textureDenials = 0
    for _ in 4 where not second.residentBytes
    {
        discard expect renderer.serviceStreaming()
    }

    Swag.require(second.residentBytes == TailBytes)
    Swag.require(images.loader.stats().bytesRead == read)
    Swag.require(renderer.colorTextures[0].id == original.id and renderer.imageStreamingStats().resident == 2 * TailBytes)
}
