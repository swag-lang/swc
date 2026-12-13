#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// GPU bytes of the levels of a streamed test texture, RGBA8: its tail, levels 128 down to 1,
// and its level zero.
const TailBytes  = 87_380_u64
const LevelBytes = 262_144_u64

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
    var renderer        = expect Renderer.create(ref device)
    renderer.settings.screenSpace.enabled = false
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 8, height: 8})
    defer gpu.destroyTarget(target)

    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    expect renderer.render(ref world, camera, target, {0, 0, 0, 1})

    // The square spans one texture unit over two units of length, and its box reaches sqrt(2)
    // units toward the camera.
    let pixels   = 4 / Math.tan(camera.verticalFov.radians * 0.5)
    let nearest  = camera.distance - Math.sqrt(2_f32)
    let expected = Math.log2(pixels / nearest / 0.5)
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
// its header read again. Each change writes only the material records that changed.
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
    var renderer        = expect Renderer.create(ref device)
    renderer.settings.screenSpace.enabled = false
    renderer.settings.emissiveLights      = true
    let budget = 2 * TailBytes + LevelBytes + 4096
    renderer.setImageMemoryBudget(budget)
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extract(ref scene)
    let target = expect gpu.createTarget({width: 8, height: 8})
    defer gpu.destroyTarget(target)
    let uploaded = device.bufferWrites.count

    var camera: OrbitCamera
    camera.fit(squareBounds(0))
    drawViewUntil(ref renderer, ref world, camera, target, budget, func(renderer: *Renderer)->bool => streamed(renderer, 0).stage == .Complete and streamed(renderer, 1).resident == 1)
    var stats = renderer.imageStreamingStats()
    Swag.require(streamed(ref renderer, 1).target == 1 and stats.evicted == 0)
    Swag.require(stats.resident == 2 * TailBytes + LevelBytes and
                 stats.visible == 1 and
                 stats.visibleSettled == 1 and
                 stats.settled == 2)

    camera.fit(squareBounds(1))
    drawViewUntil(ref renderer, ref world, camera, target, budget, func(renderer: *Renderer)->bool => streamed(renderer, 1).stage == .Complete)
    stats = renderer.imageStreamingStats()
    Swag.require(streamed(ref renderer, 0).resident == 1 and streamed(ref renderer, 0).stage == .Levels)
    Swag.require(stats.evicted == 1 and stats.resident == 2 * TailBytes + LevelBytes)

    camera.fit(squareBounds(0))
    drawViewUntil(ref renderer, ref world, camera, target, budget, func(renderer: *Renderer)->bool => streamed(renderer, 0).stage == .Complete)
    stats = renderer.imageStreamingStats()
    Swag.require(streamed(ref renderer, 1).resident == 1)
    Swag.require(stats.evicted == 2 and stats.resident == 2 * TailBytes + LevelBytes)

    // The textures hold the levels their images keep.
    Swag.require(device.texture(renderer.colorTextures[0].id).levels == LevelsFileLevels)
    Swag.require(device.texture(renderer.colorTextures[1].id).levels == LevelsFileLevels - 1)

    // After the upload, the material tables are written one changed record at a time, or two
    // neighbors when both images changed in a frame: never the default material's record.
    let table  = renderer.materialBuffer.buffer.id
    let traced = renderer.rayScene.materialArray.buffer.id
    Swag.require(renderer.rayScene.uploaded and renderer.rayScene.materials.count == 3)
    var written: [2] u32
    for index in uploaded until device.bufferWrites.count
    {
        let write = device.bufferWrites[index]
        if write.buffer == table
        {
            Swag.require(write.offset % #sizeof(MaterialRecord) == 0 and write.offset + write.size <= 2 * #sizeof(MaterialRecord))
            written[0] += 1
        }
        else if write.buffer == traced
        {
            Swag.require(write.offset % #sizeof(TracedMaterial) == 0 and write.offset + write.size <= 2 * #sizeof(TracedMaterial))
            written[1] += 1
        }
    }

    Swag.require(written[0] >= 3 and written[1] >= 3)
}
