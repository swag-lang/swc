#global namespace SoftGpu
#global #[Swag.StrictSafety]

using Swag, Core, Gpu.SoftGpu.Image

private func createFails(desc: Image.TextureDesc)->bool
{
    var failed = false
    catch { discard try Image.Texture.create(desc) } as failure
    {
        discard failure
        failed = true
    }

    return failed
}

#test
{
    // Rejected descriptions.
    Swag.require(createFails({width: 0, height: 4}))
    Swag.require(createFails({dimension: .Cube, width: 4, height: 2}))
    Swag.require(createFails({samples: 3}))
    Swag.require(createFails({samples: 4, levels: 2, width: 4, height: 4}))
    Swag.require(createFails({samples: 4, dimension: .Texture3D, depth: 2}))
    Swag.require(createFails({format: .Bc1, dimension: .Texture3D, depth: 2, width: 4, height: 4}))
    Swag.require(createFails({width: 5, height: 3, levels: 4}))
    Swag.require(createFails({depth: 2}))
    Swag.require(createFails({layers: 2}))
    Swag.require(not createFails({width: 5, height: 3, levels: 3}))
    Swag.require(not createFails({samples: 8, width: 2, height: 2, format: .Rgba16Float}))

    // The full chain and the size of each level.
    let chain = expect Image.Texture.create({dimension: .Texture3D, width: 8, height: 4, depth: 2, levels: 0})
    Swag.require(chain.levels == 4)
    Swag.require(chain.levelWidth(0) == 8 and chain.levelHeight(0) == 4 and chain.levelDepth(0) == 2)
    Swag.require(chain.levelWidth(1) == 4 and chain.levelHeight(1) == 2 and chain.levelDepth(1) == 1)
    Swag.require(chain.levelWidth(3) == 1 and chain.levelHeight(3) == 1 and chain.levelDepth(3) == 1)
    Swag.require(chain.levelWidth(4) == 0)
    let cube = expect Image.Texture.create({dimension: .Cube, width: 4, height: 4, levels: 0})
    Swag.require(cube.layers == 6 and cube.levels == 3)

    // A new texture is zero.
    let zero  = makeTexture2D(.Rgba32Float, 2, 2)
    let first = zero.fetchFloat(1, 1, 0, 0, 0, 0)
    Swag.require(bits(first.x) == 0 and bits(first.w) == 0)
}

#test
{
    // Upload and read back in the byte layout of the format.
    var texture = makeTexture2D(.Rgba8, 4, 2)
    var bytes: [32] u8
    for index in 32
    {
        bytes[index] = cast(u8, index * 7 + 3)
    }

    expect texture.upload(0, 0, bytes)
    requireBytes(texture.readBytes(0, 0), bytes)
    let texel = texture.fetchFloat(2, 1, 0, 0, 0, 0)
    let at    = (1 * 4 + 2) * 4
    Swag.require(bits(texel.x) == bits(cast(f32, bytes[at]) / 255))
    Swag.require(bits(texel.w) == bits(cast(f32, bytes[at + 3]) / 255))

    // A wrong size, level or layer is refused and changes nothing.
    var refused = false
    catch { try texture.upload(0, 0, bytes[0 to 30]) } as failure
    {
        discard failure
        refused = true
    }

    Swag.require(refused)
    refused = false
    catch { try texture.upload(1, 0, bytes) } as failure
    {
        discard failure
        refused = true
    }

    Swag.require(refused)
    requireBytes(texture.readBytes(0, 0), bytes)
    Swag.require(texture.readBytes(3, 0).count == 0)

    // A region replaces only its box.
    var patch: [8] u8 = [1, 2, 3, 4, 5, 6, 7, 8]
    expect texture.uploadRegion(0, 0, 1, 1, 0, 2, 1, 1, patch)
    var expected = bytes
    for index in 8
    {
        expected[(1 * 4 + 1) * 4 + index] = patch[index]
    }

    requireBytes(texture.readBytes(0, 0), expected)
    refused = false
    catch { try texture.uploadRegion(0, 0, 3, 1, 0, 2, 1, 1, patch) } as failure
    {
        discard failure
        refused = true
    }

    Swag.require(refused)
}

#test
{
    // Averaging 2x2 groups, level by level.
    var texture = makeRamp(4, 4, 3)
    texture.generateMip()
    for y in 2_s32
    {
        for x in 2_s32
        {
            let value = texture.fetchFloat(x, y, 0, 1, 0, 0)
            Swag.require(value.x == cast(f32, 2 * x + 20 * y) + 5.5)
        }
    }

    Swag.require(texture.fetchFloat(0, 0, 0, 2, 0, 0).x == 16.5)

    // The average rounds like a store: 127.5 of 255 goes to the even code.
    var bytes = makeTexture2D(.Rgba8, 2, 1, 2)
    expect bytes.upload(0, 0, [0, 0, 0, 255, 255, 255, 255, 255])
    bytes.generateMip()
    let level1 = bytes.readBytes(1, 0)
    Swag.require(level1.count == 4)
    Swag.require(level1[0] == 128 and level1[3] == 255)

    // Volumes average eight texels.
    var volume = expect Image.Texture.create({format: .R32Float, dimension: .Texture3D, width: 2, height: 2, depth: 2, levels: 2})
    for z in 2_s32
    {
        for y in 2_s32
        {
            for x in 2_s32
            {
                volume.storeFloat(x, y, z, 0, 0, 0, {cast(f32, x + 2 * y + 4 * z), 0, 0, 1})
            }
        }
    }

    volume.generateMip()
    Swag.require(volume.fetchFloat(0, 0, 0, 1, 0, 0).x == 3.5)

    // An integer format keeps the first texel of each group.
    var integers = expect Image.Texture.create({format: .R32Uint, width: 2, height: 2, levels: 2})
    integers.storeUint(0, 0, 0, 0, 0, 0, [9, 0, 0, 1])
    integers.storeUint(1, 0, 0, 0, 0, 0, [100, 0, 0, 1])
    integers.generateMip()
    Swag.require(integers.fetchUint(0, 0, 0, 1, 0, 0)[0] == 9)
}

#test
{
    // Multisampled storage and resolve.
    var source = expect Image.Texture.create({format: .Rgba32Float, width: 2, height: 2, samples: 4})
    let values: [4] f32 = [1, 2, 3, 6]
    for sample in 4_u32
    {
        source.storeFloat(1, 0, 0, 0, 0, sample, {values[sample], 0, 0, 1})
    }

    Swag.require(source.fetchFloat(1, 0, 0, 0, 0, 2).x == 3)
    Swag.require(source.fetchFloat(0, 0, 0, 0, 0, 2).x == 0)
    var target = makeTexture2D(.Rgba32Float, 2, 2)
    expect source.resolve(ref target)
    Swag.require(target.fetchFloat(1, 0, 0, 0, 0, 0).x == 3)
    Swag.require(target.fetchFloat(1, 0, 0, 0, 0, 0).w == 1)

    var wrong   = makeTexture2D(.Rgba8, 2, 2)
    var refused = false
    catch { try source.resolve(ref wrong) } as failure
    {
        discard failure
        refused = true
    }

    Swag.require(refused)

    // Integer formats resolve to sample zero.
    var ids = expect Image.Texture.create({format: .R32Uint, width: 1, height: 1, samples: 2})
    ids.storeUint(0, 0, 0, 0, 0, 0, [7, 0, 0, 1])
    ids.storeUint(0, 0, 0, 0, 0, 1, [9, 0, 0, 1])
    var resolved = expect Image.Texture.create({format: .R32Uint, width: 1, height: 1})
    expect ids.resolve(ref resolved)
    Swag.require(resolved.fetchUint(0, 0, 0, 0, 0, 0)[0] == 7)
}

#test
{
    // Clear sets every texel and sample, and stores outside the image are ignored.
    var texture = expect Image.Texture.create({format: .Rgba8, width: 3, height: 2, samples: 2})
    texture.clear(0, 0, {1, 0, 0, 1})
    Swag.require(bits(texture.fetchFloat(2, 1, 0, 0, 0, 1).x) == bits(1))
    texture.storeFloat(3, 0, 0, 0, 0, 0, {0, 1, 0, 1})
    texture.storeFloat(-1, 0, 0, 0, 0, 0, {0, 1, 0, 1})
    for y in 2_s32
    {
        for x in 3_s32
        {
            Swag.require(texture.fetchFloat(x, y, 0, 0, 0, 0).y == 0)
        }
    }

    Swag.require(texture.fetchFloat(3, 0, 0, 0, 0, 0).x == 0)
    Swag.require(texture.fetchFloat(0, 0, 0, 0, 0, 2).x == 0)

    var ids = expect Image.Texture.create({format: .Rg32Uint, width: 2, height: 2})
    ids.clearUint(0, 0, [70000, 5, 0, 0])
    let value = ids.fetchUint(1, 1, 0, 0, 0, 0)
    Swag.require(value[0] == 70000 and value[1] == 5)
}
