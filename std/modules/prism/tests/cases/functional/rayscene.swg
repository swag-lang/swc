#global private

using Core, Core.Math

// A scalar specular weight already lives in the trace table. A tint or a map
// still needs the material record, and a scalar edit still invalidates placement.
#test
{
    var scene = screenCube()
    let material = Material{specular: {factor: 0.375}}
    scene.materials[0] = material
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings.globalIllumination.enabled = true
    expect renderer.upload(ref scene)

    let rays = ref renderer.rayScene
    let scalar = rays.materials[0]
    Swag.require(scalar.surface.w == 0.375 and (scalar.flags & Shading.MaterialSpecular) == 0)
    Swag.require(GlobalIllumination.factorTrace(rays))

    let original = rays.probePlacementHash()
    var edited = material
    edited.specular.factor = 0.75
    let changed = rays.tracedMaterial(ref renderer, 0, edited)
    rays.replaceTracedMaterial(0, changed)
    Swag.require(changed.surface.w == 0.75 and GlobalIllumination.factorTrace(rays))
    Swag.require(rays.probePlacementHash() != original)

    edited.specular.color = {1, 0.8, 1}
    let tinted = rays.tracedMaterial(ref renderer, 0, edited)
    rays.replaceTracedMaterial(0, tinted)
    Swag.require((tinted.flags & Shading.MaterialSpecular) != 0 and not GlobalIllumination.factorTrace(rays))

    for slot in [TextureSlot.Specular, .SpecularColor]
    {
        var mapped = material
        mapped.setTexture(slot, {texture: 0})
        let traced = rays.tracedMaterial(ref renderer, 0, mapped)
        rays.replaceTracedMaterial(0, traced)
        Swag.require((traced.flags & Shading.MaterialSpecular) != 0 and not GlobalIllumination.factorTrace(rays))
    }
}

// A lamp can become an outlier without moving. Splitting the panel or
// changing the units of radiance must not change the classification.
#test
{
    for parts in [1, 16]
    {
        var scene: RayScene
        scene.materials.add(TracedMaterial{emission: {1, 1, 1}})
        scene.materials.add(TracedMaterial{emission: {1, 0, 0}})
        let area = 16.0 / cast(f32, parts)
        for _ in parts
        {
            scene.lights.add(EmissiveTriangle{material: 0, area: area})
            scene.lightShares.add(Vector3{area, area, area})
        }

        scene.lights.add(EmissiveTriangle{material: 1, area: 1})
        scene.lightShares.add(Vector3{1, 1, 1})
        scene.lightWeights.resize(scene.lights.count)
        scene.relit = true
        scene.relight()
        Swag.require(not scene.mixedEmitters)
        for scale in [1.0, 0.125]
        {
            scene.materials[0].emission = {scale, scale, scale}
            scene.materials[1].emission = {8 * scale, 0, 0}
            scene.relit = true
            scene.relight()
            Swag.require(scene.mixedEmitters)
        }

        scene.materials[1].emission = {}
        scene.relit = true
        scene.relight()
        Swag.require(not scene.mixedEmitters)
    }
}

// Every index is chosen with the probability of its weight, as the thresholds and aliases give
// it and as the stored probability says.
#test
{
    var table:   AliasTable
    let weights: [6] f32 = [1, 0, 3, 0.5, 7, 0.25]
    table.build(weights)
    Swag.require(Math.abs(table.total - 11.75) < 1e-9)
    for weight, index in weights
    {
        let expected = cast(f64, weight) / 11.75
        Swag.require(Math.abs(table.sampledProbability(cast(u32, index)) - expected) < 1e-6)
        Swag.require(Math.abs(cast(f64, table.entries[index].probability) - expected) < 1e-6)
    }

    // A grid of draws lands on each index in proportion to its weight.
    var counts: [6] u32
    let steps = 600
    for i in steps
    {
        for j in steps
        {
            counts[table.sample((cast(f32, i) + 0.5) / steps, (cast(f32, j) + 0.5) / steps)] += 1
        }
    }

    Swag.require(counts[1] == 0)
    for weight, index in weights
    {
        let share = cast(f64, counts[index]) / cast(f64, steps * steps)
        Swag.require(Math.abs(share - cast(f64, weight) / 11.75) < 0.002)
    }
}

// A table of zero total weight chooses uniformly, and rebuilding reuses it.
#test
{
    var table: AliasTable
    let zeros: [4] f32 = [0, 0, 0, 0]
    table.build(zeros)
    for index in 4
    {
        Swag.require(Math.abs(table.sampledProbability(cast(u32, index)) - 0.25) < 1e-9)
    }

    let weights: [2] f32 = [1, 3]
    table.build(weights)
    Swag.require(table.entries.count == 2)
    Swag.require(Math.abs(table.sampledProbability(1) - 0.75) < 1e-6)
}

// The hierarchy covers every item once, in leaves no larger than the leaf size where it could
// split, and every node contains its children and its items.
#test
{
    var boxes: Array!{Bounds}
    for i in 200
    {
        let x = cast(f32, (i * 37) % 101)
        let y = cast(f32, (i * 53) % 89) * 0.5
        let z = cast(f32, i % 7)
        var box: Bounds
        box.add(Vector3{x, y, z})
        box.add(Vector3{x + 1, y + 0.5, z + 2})
        boxes.add(box)
    }

    var nodes: Array!{Gpu.BvhNode}
    var order: Array!{u32}
    nodes.add(Gpu.BvhNode{})     // Another hierarchy before this one.
    let root = Gpu.buildBvh(boxes.toSlice(), 1000, ref nodes, ref order)
    Swag.require(root == 1)
    requireHierarchyCoverage(boxes.toSlice(), nodes.toSlice(), order.toSlice(), root, 1000)
}

func requireHierarchyCoverage(boxes: [..] const Bounds, nodes: [..] const Gpu.BvhNode, order: [..] const u32, root, base: u32)
{
    var seen: Array!{u32}
    seen.resize(boxes.count)
    var stack: Array!{u32}
    stack.add(root)
    while stack.count
    {
        let node = nodes[stack.popBack()]
        if node.count
        {
            for i in node.first until node.first + node.count
            {
                let item = order[i - base]
                seen[item] += 1
                let box = boxes[item]
                Swag.require(box.min.x >= node.lo.x and box.min.y >= node.lo.y and box.min.z >= node.lo.z)
                Swag.require(box.max.x <= node.hi.x and box.max.y <= node.hi.y and box.max.z <= node.hi.z)
            }

            continue
        }

        for child in node.first to node.first + 1
        {
            let inner = nodes[child]
            Swag.require(inner.lo.x >= node.lo.x and inner.lo.y >= node.lo.y and inner.lo.z >= node.lo.z)
            Swag.require(inner.hi.x <= node.hi.x and inner.hi.y <= node.hi.y and inner.hi.z <= node.hi.z)
            stack.add(child)
        }
    }

    for count in seen
    {
        Swag.require(count == 1)
    }
}

// The rows of a matrix for row vectors map points as the matrix does.
#test
{
    let transform         = Matrix4x4.createScale({2, 2, 2}).multiplied(Matrix4x4.createTranslation({1, 2, 3}))
    let rows              = affineRows(transform)
    let p                 = Vector3{0.5, -1, 4}
    let mapped            = transform.transformPoint(p)
    let expected: [3] f32 = [mapped.x, mapped.y, mapped.z]
    Swag.require(Math.abs(mapped.x - 2) < 1e-5 and Math.abs(mapped.z - 11) < 1e-5)
    for row in 3
    {
        let value = rows[row].x * p.x + rows[row].y * p.y + rows[row].z * p.z + rows[row].w
        Swag.require(Math.abs(value - expected[row]) < 1e-5)
    }
}

// Resampled importance sampling, as the emissive lighting pass runs it: candidates drawn from a
// source density, one kept with probability proportional to its target over its source, then
// weighted by W = sum / (M target). Over many trials the estimate f(y) W converges to the
// integral of f, even with a target that only resembles it; and merging two reservoirs weighted
// by their counts keeps it.
#test
{
    // Integrand on [0, 1): f(x) = 3 x^2, whose integral is one; target p(x) = x; source uniform.
    func f(x: f64)->f64      => 3 * x * x
    func target(x: f64)->f64 => x

    struct Reservoir
    {
        chosen: f64
        sum:    f64
        count:  f64
        target: f64
    }

    var random: Random.Generator
    random.seedU32(12345)

    func update(r: *Reservoir, x, weight, count, p: f64, u: f64)
    {
        r.sum   += weight
        r.count += count
        if weight > 0 and u * r.sum < weight
        {
            r.chosen = x
            r.target = p
        }
    }

    func weightOf(r: Reservoir)->f64 => r.target > 0 ? r.sum / (r.count * r.target) : 0

    func stream(random: *Random.Generator, candidates: u32)->Reservoir
    {
        var result: Reservoir
        for _ in candidates
        {
            let x = random.nextF64()
            update(ref result, x, target(x), 1, target(x), random.nextF64())
        }

        return result
    }

    let trials = 200000
    var single, merged: f64
    for _ in trials
    {
        let a = stream(ref random, 4)
        single += f(a.chosen) * weightOf(a)

        let b = stream(ref random, 8)
        var c: Reservoir
        update(ref c, a.chosen, target(a.chosen) * weightOf(a) * a.count, a.count, target(a.chosen), random.nextF64())
        update(ref c, b.chosen, target(b.chosen) * weightOf(b) * b.count, b.count, target(b.chosen), random.nextF64())
        merged += f(c.chosen) * weightOf(c)
    }

    Swag.require(Math.abs(single / trials - 1) < 0.01)
    Swag.require(Math.abs(merged / trials - 1) < 0.01)
}

// A change of view or punctual lights keeps the uploaded placements and emissive table.
// Independent removals from two copies of a world still describe different placements.
#test
{
    var scene = screenCube()
    scene.meshes[0].primitives[0].material = 0
    scene.materials[0].emissive = {1, 0.5, 0.25}

    var device: RecordingDevice
    device.featureSet.rayQuery = false
    let gpu: IDevice = ref device
    var renderer     = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings.solarSky.enabled = false
    let settings = RenderSettings{globalIllumination: {enabled: true}}
    expect renderer.upload(ref scene, [settings])
    Swag.require(renderer.rayScene.uploaded)
    var world: RenderWorld
    world.extract(ref scene)
    let first  = world.add(0, Matrix4x4.createTranslation({2, 0, 0}))
    let second = world.add(0, Matrix4x4.createTranslation({5, 0, 0}))

    var camera: OrbitCamera
    camera.target = {1000, 1000, 1000}
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    expect renderer.render(ref world, camera, target, {})
    expect renderer.prepareTracedFrame(ref world, {}, {0, 1, 0})
    Swag.require(renderer.rayScene.placedCount() == 3 and renderer.rayScene.frame.counts[0] == 36)
    let revision = renderer.rayScene.instanceRevision
    let placementHash = renderer.rayScene.probePlacementHash()
    let begin    = device.bufferWrites.count
    discard world.addLight(Light{kind: .Point, intensity: 10}, Matrix4x4.createTranslation({7, 0, 0}))
    expect renderer.prepareTracedFrame(ref world, {cameraPosition: [3, 0, 0, 1]}, {0, 1, 0})
    Swag.require(renderer.rayScene.instanceRevision == revision)
    Swag.require(renderer.rayScene.punctual[0].position.x == 7)
    Swag.require(renderer.rayScene.probePlacementHash() == placementHash)
    for write in device.bufferWrites[begin until device.bufferWrites.count]
    {
        Swag.require(write.buffer != renderer.rayScene.lightArray.buffer.id and write.buffer != renderer.rayScene.lightTableArray.buffer.id)
    }

    var moving: LightHandle
    for i in TracedLightBounds.MinBoundedLights
    {
        moving = world.addLight({kind: .Point, intensity: 1, range: 2},
                                Matrix4x4.createTranslation({cast(f32, i) * 4, 0, 0}))
    }

    expect renderer.prepareTracedFrame(ref world, {}, {0, 1, 0})
    let bounds = renderer.rayScene.punctualBounds.data.buffer
    Swag.require(bounds.isValid() and renderer.rayScene.frame.punctualBounds != 0)
    let beforeBounds = cast([*] const Vector4, device.contents[bounds.id - 1].toSlice().buffer)[1]
    let beforeRepeat = device.bufferWrites.count
    expect renderer.prepareTracedFrame(ref world, {cameraPosition: [9, 0, 0, 1]}, {0, 1, 0})
    for write in device.bufferWrites[beforeRepeat until device.bufferWrites.count]
    {
        Swag.require(write.buffer != bounds.id, "camera motion rebuilt the world light hierarchy")
    }

    let beforeColor = device.bufferWrites.count
    world.setLight(moving, {kind: .Point, color: {0, 1, 0}, intensity: 3, range: 2})
    expect renderer.prepareTracedFrame(ref world, {}, {0, 1, 0})
    Swag.require(renderer.rayScene.punctual.back().radiance.y == 3)
    for write in device.bufferWrites[beforeColor until device.bufferWrites.count]
    {
        Swag.require(write.buffer != bounds.id, "changing a lamp's color rebuilt its spatial index")
    }

    world.setLightTransform(moving, Matrix4x4.createTranslation({-20, 0, 0}))
    expect renderer.prepareTracedFrame(ref world, {}, {0, 1, 0})
    let current = renderer.rayScene.punctualBounds.data.buffer
    let afterBounds = cast([*] const Vector4, device.contents[current.id - 1].toSlice().buffer)[1]
    Swag.require(beforeBounds.x > -3 and afterBounds.x < -21, "the world hierarchy kept the old light placement")

    var other = world
    world.remove(first)
    other.remove(second)
    expect renderer.prepareTracedFrame(ref world, {}, {0, 1, 0})
    Swag.require(renderer.rayScene.placedCount() == 2 and renderer.rayScene.frame.counts[0] == 24)
    Swag.require(renderer.rayScene.placedInstance(1).toWorld[0].w == 5)
    expect renderer.prepareTracedFrame(ref other, {}, {0, 1, 0})
    Swag.require(renderer.rayScene.placedCount() == 2 and renderer.rayScene.placedInstance(1).toWorld[0].w == 2)
    other.setTransform(first, Matrix4x4.createTranslation({9, 0, 0}))
    expect renderer.prepareTracedFrame(ref other, {}, {0, 1, 0})
    Swag.require(renderer.rayScene.placedInstance(1).toWorld[0].w == 9)
    let rays = ref renderer.rayScene
    let moved = rays.probePlacementHash()
    Swag.require(moved != placementHash)
    var material = rays.materials[0]
    material.baseColor.w *= 0.5
    rays.replaceTracedMaterial(0, material)
    let edited = rays.probePlacementHash()
    Swag.require(edited != moved)
    let beforeTexture = material.textures[0]
    rays.retexture(0, cast(u32, TextureSlot.BaseColor), beforeTexture ^ 1)
    let textured = rays.probePlacementHash()
    Swag.require(textured != edited)
    rays.retexture(0, cast(u32, TextureSlot.BaseColor), beforeTexture)
    Swag.require(rays.probePlacementHash() == edited)
    rays.revision += 1
    let newGeometry = rays.probePlacementHash()
    Swag.require(newGeometry != edited)
    expect renderer.upload(ref scene, [settings])
    Swag.require(renderer.rayScene.probePlacementHash() != newGeometry)
}

// Changing a transform inside identical bounds updates the traced instance without rebuilding
// or uploading the top-level BVH. A later move outside the old bounds must update both.
#test
{
    let scene = screenCube()
    var device: RecordingDevice
    device.featureSet.rayQuery = false
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    let settings = RenderSettings{globalIllumination: {enabled: true}}
    expect renderer.upload(ref scene, [settings])
    var world: RenderWorld
    world.extract(ref scene)
    let moved = world.instanceOf(0)
    for i in 12
    {
        discard world.add(0, Matrix4x4.createTranslation({2 + 2 * cast(f32, i), 0, 0}))
    }

    var camera: OrbitCamera
    camera.target = {1000, 1000, 1000}
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    expect renderer.render(ref world, camera, target, {})
    expect renderer.prepareTracedFrame(ref world, {}, {0, 1, 0})
    let rays = ref renderer.rayScene
    let nodeBuffer = rays.tlasNodeArray.buffer
    let instanceBuffer = rays.instanceArray.buffer
    let root = rays.tlasNodes[0]
    let before = device.bufferWrites.count
    let revision = rays.instanceRevision
    world.setTransform(moved, Matrix4x4.createScale({-1, 1, -1}))
    expect renderer.prepareTracedFrame(ref world, {}, {0, 1, 0})
    Swag.require(rays.instanceRevision != revision and Memory.bytesEqual(ref root, ref rays.tlasNodes[0]))
    Swag.require(rays.tlasNodeArray.buffer.id == nodeBuffer.id)
    var uploadedInstanceBytes = 0_u64
    for write in device.bufferWrites[before until device.bufferWrites.count]
    {
        Swag.require(write.buffer != nodeBuffer.id)
        if write.buffer == instanceBuffer.id
        {
            uploadedInstanceBytes += write.size
            Swag.require(write.offset == rays.orderedLocations[0] * #sizeof(TracedInstance))
        }
    }

    Swag.require(uploadedInstanceBytes == #sizeof(TracedInstance))
    for index, leaf in rays.instanceOrder where index == 0
    {
        Swag.require(rays.ordered[leaf].toWorld[0].x == -1)
    }

    world.setTransform(moved, Matrix4x4.createTranslation({-30, 0, 0}))
    expect renderer.prepareTracedFrame(ref world, {}, {0, 1, 0})
    Swag.require(rays.tlasNodes[0].lo.x == -30.5)
    let uploaded = device.contents[rays.tlasNodeArray.buffer.id - 1].toSlice()
    let size = rays.tlasNodes.count * #sizeof(Gpu.BvhNode)
    Swag.require(uploaded.count >= size and Memory.compare(uploaded.buffer, rays.tlasNodes.toSlice().buffer, size) == 0)
}

// An isolated move refits the existing order. A move whose cost would stretch the hierarchy
// substantially uses the same full build as a fresh ray scene.
#test
{
    let scene = screenCube()
    var device: RecordingDevice
    device.featureSet.rayQuery = false
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    let settings = RenderSettings{globalIllumination: {enabled: true}}
    expect renderer.upload(ref scene, [settings])
    var world: RenderWorld
    world.extract(ref scene)
    let moved = world.instanceOf(0)
    var placements: Array!{InstanceHandle}
    placements.add(moved)
    for i in 1 until 128
    {
        placements.add(world.add(0, Matrix4x4.createTranslation({cast(f32, i % 16) * 2, cast(f32, i / 16) * 2, 0})))
    }

    var camera: OrbitCamera
    camera.target = {1000, 1000, 1000}
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    expect renderer.render(ref world, camera, target, {})
    expect renderer.prepareTracedFrame(ref world, {}, {0, 1, 0})
    let rays = ref renderer.rayScene
    let initialCost = rays.placementBuildCost
    let order = rays.instanceOrder
    let nodeBuffer = rays.tlasNodeArray.buffer
    let instanceBuffer = rays.instanceArray.buffer
    let beforeRefit = device.bufferWrites.count
    Swag.require(initialCost > 0)

    world.setTransform(moved, Matrix4x4.createTranslation({-1, 0, 0}))
    expect renderer.prepareTracedFrame(ref world, {}, {0, 1, 0})
    Swag.require(rays.placementBuildCost == initialCost and rays.tlasNodes[0].lo.x == -1.5)
    Swag.require(Slice.equals(order.toSlice(), rays.instanceOrder.toSlice()))
    requireHierarchyCoverage(rays.instanceBoxes.toSlice(), rays.tlasNodes.toSlice(), rays.instanceOrder.toSlice(), 0, 0)
    Swag.require(rays.tlasNodeArray.buffer.id == nodeBuffer.id)
    var refitBytes, instanceBytes: u64
    for write in device.bufferWrites[beforeRefit until device.bufferWrites.count]
    {
        if write.buffer == nodeBuffer.id
        {
            refitBytes += write.size
        }
        else if write.buffer == instanceBuffer.id
        {
            instanceBytes += write.size
        }
    }

    Swag.require(instanceBytes == #sizeof(TracedInstance))

    let bytes = rays.tlasNodes.count * #sizeof(Gpu.BvhNode)
    let refitted = device.contents[nodeBuffer.id - 1].toSlice()
    Swag.require(refitBytes > 0 and refitBytes < bytes)
    Swag.require(refitted.count >= bytes and Memory.compare(refitted.buffer, rays.tlasNodes.toSlice().buffer, bytes) == 0)

    // Baked irradiance changes have their own upload, without copying the instances or hierarchy.
    let beforeIrradiance = device.bufferWrites.count
    Swag.require(world.updateBakedIrradiance(moved.slot, 3))
    world.notePlacementChange()
    expect renderer.prepareTracedFrame(ref world, {}, {0, 1, 0})
    Swag.require(rays.orderedIrradiance[rays.orderedLocations[0]] == 3 and rays.irradianceArray.buffer.isValid())
    for write in device.bufferWrites[beforeIrradiance until device.bufferWrites.count]
    {
        Swag.require(write.buffer != nodeBuffer.id and write.buffer != instanceBuffer.id)
    }

    // A transform with a retained binding refits the existing placement without uploading
    // either the irradiance indices or the unchanged light table.
    let beforeBakedMove = device.bufferWrites.count
    world.setTransform(moved, Matrix4x4.createTranslation({-3, 0, 0}))
    expect renderer.prepareTracedFrame(ref world, {}, {0, 1, 0})
    Swag.require(rays.orderedIrradiance[rays.orderedLocations[0]] == 3)
    for write in device.bufferWrites[beforeBakedMove until device.bufferWrites.count]
    {
        Swag.require(write.buffer != rays.irradianceArray.buffer.id and write.buffer != rays.lightArray.buffer.id)
    }

    // A binding edit may share a placement update with a different slot's journal entry.
    // The full build must still see the binding even if that slot did not move.
    Swag.require(world.updateBakedIrradiance(moved.slot, 5))
    world.logChange(placements[1].slot)
    world.notePlacementChange()
    expect renderer.prepareTracedFrame(ref world, {}, {0, 1, 0})
    Swag.require(rays.orderedIrradiance[rays.orderedLocations[0]] == 5)

    // A dense edit to orientations keeps the order but repacks and copies the whole table.
    let beforeDense = device.bufferWrites.count
    for i in 16 until 40
    {
        let transform = Matrix4x4.createScale({-1, 1, -1}).multiplied(Matrix4x4.createTranslation({cast(f32, i % 16) * 2, cast(f32, i / 16) * 2, 0}))
        world.setTransform(placements[i], transform)
    }

    expect renderer.prepareTracedFrame(ref world, {}, {0, 1, 0})
    let tableBytes = rays.ordered.count * #sizeof(TracedInstance)
    var repackedBytes = 0_u64
    for write in device.bufferWrites[beforeDense until device.bufferWrites.count]
    {
        Swag.require(write.buffer != nodeBuffer.id)
        if write.buffer == instanceBuffer.id
        {
            repackedBytes += write.size
        }
    }

    let repacked = device.contents[instanceBuffer.id - 1].toSlice()
    Swag.require(repackedBytes == tableBytes and Memory.compare(repacked.buffer, rays.ordered.toSlice().buffer, tableBytes) == 0)

    // Independent leaf paths meet at shared ancestors. Their bounds and cumulative cost must
    // match a scan of all nodes even when both branches change at once.
    world.setTransform(placements[1], Matrix4x4.createTranslation({-2, 0, 0}))
    world.setTransform(placements[127], Matrix4x4.createTranslation({31, 14, 0}))
    expect renderer.prepareTracedFrame(ref world, {}, {0, 1, 0})
    Swag.require(rays.placementBuildCost == initialCost and Slice.equals(order.toSlice(), rays.instanceOrder.toSlice()))
    requireHierarchyCoverage(rays.instanceBoxes.toSlice(), rays.tlasNodes.toSlice(), rays.instanceOrder.toSlice(), 0, 0)
    var cost = 0.0_f64
    for node in rays.tlasNodes
    {
        cost += cast(f64, Gpu.boxArea({min: node.lo, max: node.hi})) * Math.max(node.count, 1)
    }

    Swag.require(Math.abs(rays.placementCost - cost) < 1e-6)
    world.setTransform(moved, Matrix4x4.createTranslation({-100000, 0, 0}))
    expect renderer.prepareTracedFrame(ref world, {}, {0, 1, 0})
    Swag.require(rays.placementBuildCost > initialCost and rays.tlasNodes[0].lo.x == -100000.5)
    Swag.require(rays.orderedIrradiance[rays.orderedLocations[0]] == 5)
    var nodes: Array!{Gpu.BvhNode}
    var builtOrder: Array!{u32}
    discard Gpu.buildBvh(rays.instanceBoxes.toSlice(), 0, ref nodes, ref builtOrder)
    Swag.require(Slice.equals(builtOrder.toSlice(), rays.instanceOrder.toSlice()) and nodes.count == rays.tlasNodes.count)
    let size = nodes.count * #sizeof(Gpu.BvhNode)
    Swag.require(Memory.compare(nodes.toSlice().buffer, rays.tlasNodes.toSlice().buffer, size) == 0)
}

// Moving an opaque receiver preserves the mesh-emitter tables of other placements.
// A large receiver move can change the sparsity of the emitters in the new scene bounds.
#test
{
    var scene = screenCube()
    let emittingMaterial = cast(u32, scene.materials.count)
    scene.materials.add(Material{emissive: {1, 0.5, 0.25}})
    var lamp = scene.meshes[0]
    lamp.primitives[0].material = emittingMaterial
    let lampMesh = cast(u32, scene.meshes.count)
    scene.meshes.add(#move lamp)

    var device: RecordingDevice
    device.featureSet.rayQuery = false
    let gpu: IDevice = ref device
    let settings = RenderSettings{globalIllumination: {enabled: true}}
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    expect renderer.upload(ref scene, [settings])
    var world: RenderWorld
    world.extract(ref scene)
    let moved = world.instanceOf(0)
    let emitter = world.add(lampMesh, Matrix4x4.createTranslation({0, 0, 5}))
    for i in 1 until 128
    {
        discard world.add(0, Matrix4x4.createTranslation({cast(f32, i % 16) * 2, cast(f32, i / 16) * 2, 0}))
    }

    let rays = ref renderer.rayScene
    expect rays.preparePlacements(gpu, ref world)
    let light = rays.lights[0]
    let lightRevision = rays.lightRevision
    let lightBuffer = rays.lightArray.buffer
    let tableBuffer = rays.lightTableArray.buffer
    Swag.require(rays.lightWeights.count == 12 and not rays.sparseEmitters)

    let beforeMove = device.bufferWrites.count
    world.setTransform(moved, Matrix4x4.createTranslation({-25000, 0, 0}))
    expect rays.preparePlacements(gpu, ref world)
    Swag.require(rays.sparseEmitters and rays.lightRevision == lightRevision)
    Swag.require(Memory.bytesEqual(ref rays.lights[0], ref light))
    for write in device.bufferWrites[beforeMove until device.bufferWrites.count]
    {
        Swag.require(write.buffer != lightBuffer.id and write.buffer != tableBuffer.id,
                     "moving an opaque receiver uploaded the unchanged emitter table")
    }

    discard rays.probePlacementHash()
    let blocks = rays.placementBlockHashes.count
    let beforeLamp = device.bufferWrites.count
    world.setTransform(emitter, Matrix4x4.createTranslation({0, 0, 6}))
    expect rays.preparePlacements(gpu, ref world)
    Swag.require(rays.lights[0].translation == light.translation + Vector3{0, 0, 1})
    Swag.require(rays.lightRevision == lightRevision)
    Swag.require(blocks != 0 and rays.placementBlockHashes.count == blocks,
                 "moving one mesh light discarded the unchanged placement blocks")
    var uploaded = false
    for write in device.bufferWrites[beforeLamp until device.bufferWrites.count] where write.buffer == lightBuffer.id
    {
        uploaded = true
    }

    Swag.require(uploaded)

    let scale = Matrix4x4.createScale({-2, 1, 1}).multiplied(Matrix4x4.createTranslation({0, 0, 6}))
    world.setTransform(emitter, scale)
    expect rays.preparePlacements(gpu, ref world)
    Swag.require(rays.lightRevision == lightRevision + 1 and rays.lightKeys.count == 1)
    let lights = rays.lights
    let weights = rays.lightWeights
    let proposals = rays.lightTable.entries
    rays.preparedPlacement = 0
    rays.place(ref world)
    Swag.require(rays.lightRevision == lightRevision + 1)
    Swag.require(lights.count == rays.lights.count and proposals.count == rays.lightTable.entries.count)
    Swag.require(Memory.compare(lights.toSlice().buffer, rays.lights.toSlice().buffer, lights.count * #sizeof(EmissiveTriangle)) == 0)
    Swag.require(Slice.equals(weights.toSlice(), rays.lightWeights.toSlice()))
    Swag.require(Memory.compare(proposals.toSlice().buffer, rays.lightTable.entries.toSlice().buffer, proposals.count * #sizeof(AliasEntry)) == 0)
}

// The static camera selects secondary geometry independently of raster
// slots. Changing the eye can replace a ray instance at the same count.
#test
{
    var scene = screenCube()
    scene.rayVisibility = {distance: 10, minRadiusDegrees: 5}
    for x in [0_f32, 40]
    {
        scene.nodes[0].instances.add(Transform3{{x, 0, 0}, Quaternion.Identity, Vector3.One})
    }

    scene.nodes[0].instances.add(Transform3{{5, 0, 0}, Quaternion.Identity, {0.01, 0.01, 0.01}})
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings.globalIllumination.enabled = true
    expect renderer.upload(ref scene)
    var world: RenderWorld
    world.extractCameraScene(ref scene, {}, false)
    let rays = ref renderer.rayScene
    rays.place(ref world)
    Swag.require(world.instanceCount() == 3 and rays.placedCount() == 1)
    Swag.require(rays.placedInstance(0).toWorld[0].w == 0)
    let firstSeeds = RayScene.placementCoverageSeeds(ref world)
    let revision = world.raySelection.revision
    world.updateDistanceBlocks(ref scene, {0, 0, 1}, false)
    Swag.require(world.raySelection.revision == revision)
    world.updateDistanceBlocks(ref scene, {40, 0, 0}, false)
    rays.place(ref world)
    Swag.require(rays.placedCount() == 1 and rays.placedInstance(0).toWorld[0].w == 40)
    let secondSeeds = RayScene.placementCoverageSeeds(ref world)
    world.updateDistanceBlocks(ref scene, {80, 0, 0}, false)
    rays.place(ref world)
    Swag.require(not rays.placedCount())
    world.updateDistanceBlocks(ref scene, {}, true)
    rays.place(ref world)
    Swag.require(rays.placedCount() == 3 and world.still)
    let seeds = RayScene.placementCoverageSeeds(ref world)
    Swag.require(firstSeeds.count == 1 and secondSeeds.count == 1)
    Swag.require(firstSeeds[0] == seeds[0] and secondSeeds[0] == seeds[1] and seeds[0] != seeds[1])
}

// Journal-driven placement produces the same dense records and bounds as a fresh build. A hole,
// a slot reuse, a world copy and lost log history exercise the fallback to that full build.
#test
{
    var scene = screenCube()
    var second = scene.meshes[0]
    var extra = second.primitives[0]
    for ref position in extra.positions
    {
        position.z += 2
    }

    second.primitives.add(#move extra)
    scene.meshes.add(#move second)
    var device: RecordingDevice
    device.featureSet.rayQuery = false
    let gpu: IDevice = ref device
    let settings = RenderSettings{globalIllumination: {enabled: true}}
    var renderer = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    var reference = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    expect renderer.upload(ref scene, [settings])
    expect reference.upload(ref scene, [settings])
    var world: RenderWorld
    world.extract(ref scene)
    let first = world.instanceOf(0)
    var placements: Array!{InstanceHandle}
    for i in 1 until 128
    {
        placements.add(world.add(cast(u32, i % 2), Matrix4x4.createTranslation({cast(f32, i % 16) * 2, cast(f32, i / 16) * 2, 0})))
    }

    let removed = placements[9]
    world.remove(removed)
    let rays = ref renderer.rayScene
    let fresh = ref reference.rayScene
    rays.place(ref world)
    let originalHash = rays.probePlacementHash()
    Swag.require(rays.placementStarts[removed.slot] == rays.placementStarts[removed.slot + 1])

    func requireSamePlacements(rays, fresh: *RayScene, world: *const RenderWorld)
    {
        rays.place(world)
        fresh.preparedPlacement = 0
        fresh.place(world)
        Swag.require(rays.placedCount() == fresh.placedCount() and rays.ordered.count == fresh.ordered.count)
        Swag.require(rays.probePlacementHash() == fresh.probePlacementHash())
        let count = rays.placedCount()
        for index in count
        {
            Swag.require(Memory.bytesEqual(rays.placedInstance(index), fresh.placedInstance(index)))
        }

        Swag.require(Memory.compare(rays.instanceBoxes.toSlice().buffer, fresh.instanceBoxes.toSlice().buffer, count * #sizeof(Bounds)) == 0)
        for instance, index in rays.instanceOrder
        {
            Swag.require(rays.orderedLocations[instance] == index)
        }

        requireHierarchyCoverage(rays.instanceBoxes.toSlice(), rays.tlasNodes.toSlice(), rays.instanceOrder.toSlice(), 0, 0)
    }

    world.setTransform(first, Matrix4x4.createTranslation({-1, 0, 0}))
    world.setTransform(first, Matrix4x4.createTranslation({-2, 0, 0}))
    world.setTransform(placements[0], Matrix4x4.createTranslation({2, -1, 0}))
    requireSamePlacements(rays, fresh, ref world)

    let movedHash = rays.probePlacementHash()
    Swag.require(movedHash != originalHash)
    let far = placements[111]
    let farTransform = world.transforms[far.slot]
    world.setTransform(far, Matrix4x4.createTranslation({25, 16, 0}))
    rays.place(ref world)
    world.setTransform(first, Matrix4x4.createIdentity())
    rays.place(ref world)
    requireSamePlacements(rays, fresh, ref world)
    Swag.require(rays.probePlacementHash() != movedHash)

    world.setTransform(far, farTransform)
    world.setTransform(placements[0], Matrix4x4.createTranslation({2, 0, 0}))
    requireSamePlacements(rays, fresh, ref world)
    Swag.require(rays.probePlacementHash() == originalHash)

    world.setTransform(first, Matrix4x4.createScale({0, 1, 1}))
    requireSamePlacements(rays, fresh, ref world)
    world.setTransform(first, Matrix4x4.createIdentity())
    requireSamePlacements(rays, fresh, ref world)

    let replacement = world.add(1, Matrix4x4.createTranslation({21, 0, 0}))
    Swag.require(replacement.slot == removed.slot and replacement.generation != removed.generation)
    requireSamePlacements(rays, fresh, ref world)

    var copied = world
    copied.setTransform(first, Matrix4x4.createTranslation({-3, 0, 0}))
    requireSamePlacements(rays, fresh, ref copied)
    requireSamePlacements(rays, fresh, ref world)

    let edits = world.changeRing.count + 1
    for i in edits
    {
        world.setTransform(first, Matrix4x4.createTranslation({-1 - cast(f32, i % 2), 0, 0}))
    }

    requireSamePlacements(rays, fresh, ref world)
}

// The raster grid and traced table select the same tinted sources across ties, solar replacement
// and changes at the four-light cutoff.
#test
{
    var scene = screenCube()
    var device: RecordingDevice
    device.featureSet.rayQuery = false
    let gpu: IDevice = ref device
    var renderer     = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings.solarSky.enabled = false
    let settings = RenderSettings{globalIllumination: {enabled: true}}
    expect renderer.upload(ref scene, [settings])
    var world: RenderWorld
    world.extract(ref scene)
    let powers: [6] f32 = [10, 6, 3, 7, 5, 5]
    let colors: [3] Vector3 = [{1, 0, 0}, {0, 1, 0}, {0, 0, 1}]
    var competing: LightHandle
    for index in 16
    {
        let intensity = index < powers.count ? powers[index] : 1
        let handle = world.addLight({kind: .Directional, intensity: intensity, color: colors[index % colors.count]},
                                    Matrix4x4.createTranslation({cast(f32, index), 0, 0}))
        if index == 5
        {
            competing = handle
        }
    }

    var camera: OrbitCamera
    camera.fit(scene.bounds())
    let target = expect gpu.createTarget({width: 16, height: 16})
    defer gpu.destroyTarget(target)
    expect renderer.render(ref world, camera, target, {})
    func checkSelection(renderer: *Renderer, gpu: IDevice, world: *const RenderWorld, sun: RenderLight, expected: [4] u32)
    {
        var grid: LightGrid
        grid.buildWithSun(world, gridView(), sun)
        expect renderer.rayScene.prepareFrame(gpu, world, {}, unwrap renderer.frameEnvironment,
                                              renderer.clampSampler, renderer.baker.brdfTable, {}, sun)
        Swag.require(grid.directional.count == expected.count and renderer.rayScene.punctualCounts[1] == expected.count)
        for slot, i in expected
        {
            let record = grid.lightIndex(slot)
            Swag.require(grid.directional[i] == record)
            let traced = renderer.rayScene.punctual[i]
            Swag.require(traced.position.x == (sun.live and slot == 0 ? sun.position.x : cast(f32, slot)))
            requireVector(traced.radiance, vector3Of(grid.gpuLights[record].intensity))
            requireVector(traced.direction, vector3Of(grid.gpuLights[record].direction))
        }
    }

    checkSelection(ref renderer, gpu, ref world, {}, [0, 3, 1, 4])
    var sun = RenderLight{live: true, kind: .Directional, position: {-1, 0, 0}, direction: {0, -1, 0}, radiance: {0, 0, 4}}
    checkSelection(ref renderer, gpu, ref world, sun, [3, 1, 4, 5])
    sun.radiance.z = 8
    checkSelection(ref renderer, gpu, ref world, sun, [0, 3, 1, 4])

    world.setLight(competing, {kind: .Directional, intensity: 9, color: {0, 0, 1}})
    checkSelection(ref renderer, gpu, ref world, sun, [5, 0, 3, 1])
}

// The error a traced scene allows its proxies comes from the bounds of the scene for every view,
// whatever the order of the views and whichever of them traces the probes.
#test
{
    var scene = screenCube()
    var device: RecordingDevice
    device.featureSet.rayQuery = false
    let gpu: IDevice = ref device
    var renderer     = expect Renderer.create(gpu, {quality: .Reference, cook: {enabled: false}})
    renderer.settings.screenSpace.enabled = true
    let reflections = RenderSettings{screenSpace: {enabled: true}, tracedReflections: {enabled: true}, globalIllumination: {proxyError: 0.1}}
    let probes      = RenderSettings{globalIllumination: {enabled: true, proxyError: 0.5}}
    expect renderer.upload(ref scene, [reflections, probes])
    let first = renderer.streamingProxyBound
    expect renderer.upload(ref scene, [probes, reflections])
    Swag.require(first > 0 and first == renderer.streamingProxyBound)
    Swag.require(first < 0.1, "the view without probes measured its proxies against no scene")
}

private impl RayScene
{
    func emissionForTest(scene: *const Scene, primitive: *const Primitive, material: Material)->Array!{Vector3} => emissionOf(scene, primitive, material)
}

// A surface without opacity stays out of the light list, and the power of a panel follows the texels its sampler reads.
#test
{
    for mode in AlphaMode
    {
        let clear = Material{emissive: {1, 1, 1}, baseColor: {1, 1, 1, 0}, alphaMode: mode}
        Swag.require(RayScene.lightsScene(clear) == (mode == .Opaque))
        var thin = clear
        thin.baseColor.w = 0.1
        Swag.require(RayScene.lightsScene(thin), "a surface that a texture or a clip can show is left out")
    }

    // Black on the left half, white on the right one.
    var scene: Scene
    var map = Pixel.Image.create(8, 2, .RGBA8)
    map.fill(Pixel.Color.fromRgb(255, 255, 255))
    for x in 4
    {
        for y in 2_u64
        {
            Memory.set(map.pixels.storage() + y * cast(u64, map.rowStride) + cast(u64, x) * 4, 0, 3)
        }
    }

    scene.images.add(map)
    var primitive: Primitive
    primitive.positions.add([{0, 0, 0}, {1, 0, 0}, {0, 1, 0}])
    primitive.indices.add([0, 1, 2])

    // The coordinate that the panel reads, and whether each wrapping gives white there.
    let cases: [4] struct {u: f32, white: [3] bool} = [
        {2.1,  [false, true, false]},
        {-0.1, [true, false, false]},
        {1.1,  [false, true, true]},
        {-1.9, [false, false, false]}]
    for wrap in TextureWrap
    {
        scene.samplers.clear()
        scene.samplers.add(Sampler{wrapS: wrap, wrapT: wrap})
        scene.textures.clear()
        scene.textures.add({image: 0, sampler: 0})
        var material = Material{emissive: {1, 1, 1}}
        material.setTexture(.Emissive, {texture: 0})
        for sample in cases
        {
            primitive.texCoordSets.clear()
            primitive.texCoordSets.resize(1)
            primitive.texCoordSets[0].add([{sample.u, 0.5}, {sample.u, 0.5}, {sample.u, 0.5}])
            let share = RayScene.emissionForTest(ref scene, ref primitive, material)
            Swag.require(share.count == 1 and share[0].x == (sample.white[cast(u32, wrap)] ? 1.0 : 0.01))
        }
    }
}

// A View's render-only mirror preserves authored identities used for ray coverage.
#test
{
    var scene = screenCube()
    scene.nodes[0].instances.add(Transform3{{2, 0, 0}, Quaternion.Identity, Vector3.One})
    scene.nodes[0].instances.add(Transform3{{4, 0, 0}, Quaternion.Identity, Vector3.One})
    var source, mirror: RenderWorld
    source.extract(ref scene)
    var handoff: WorldHandoff
    Swag.require(handoff.publish(ref source) and handoff.receiveForRender(ref mirror) == 1)
    Swag.require(mirror.nodeWorlds.isEmpty())
    let sourceSeeds = RayScene.placementCoverageSeeds(ref source)
    let mirrorSeeds = RayScene.placementCoverageSeeds(ref mirror)
    Swag.require(sourceSeeds.toSlice() == mirrorSeeds.toSlice())
}
