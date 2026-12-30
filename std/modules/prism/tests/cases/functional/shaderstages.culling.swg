#global internal

using Core, Core.Math

// Instances around a [[ScreenScene]], and what the culling of a frame reads of them.
//
// Each buffer is the one of a frame, with the smallest rooms. The primitives have a bucket of their own, a shared one, none, or the
// marks of those that are only measured or that seed the cut.
struct CullScene
{
    records: Array!{Shading.DrawConstants}     // The frame draw record of each slot.
    slots:   Array!{Shading.F32x4}
    boxes:   Array!{Shading.F32x4}
    meshes:  Array!{u32}
    tree:    Array!{u32}
    planes:  Array!{f32}     // Of the camera, then of a view beside it.
    clip:    Array!{f32}     // The transform to clip, the eye, the pixels and the area.
}

impl CullScene
{
    const Slots      = 180_u32
    const Primitives = 8_u32
    const Buckets    = 6_u32
    const Capacity   = 600_u32     // Of each list.
    const Leaves     = 3_u32
    const Generation = 5_u32
    const None       = 0xFFFFFFFF_u32
    const Demand     = 0xFFFFFFFE_u32
    const Seed       = 0xFFFFFFFD_u32

    // Bucket of each primitive, unmirrored then mirrored.
    const Targets: [Primitives * 2] u32 = [0, 1, 2, 2, Demand, 3, Seed, Seed, 4, None, 5, 5, Seed, Seed, None, 3]
    const Firsts:  [5] u32 = [0, 1, 3, 6, 8]

    func create(scene: *const ScreenScene)->CullScene
    {
        var result: #returntype
        var random: Random.Generator
        random.seedU32(11)
        func bits(x: u32)->f32 => cast #bit (f32, x)
        for _ in Primitives
        {
            result.boxes.add([random.nextF32(-0.2, 0.2), random.nextF32(-0.2, 0.2), random.nextF32(-0.2, 0.2), 0])
            result.boxes.add([random.nextF32(0.02, 0.2), random.nextF32(0.02, 0.2), random.nextF32(0.02, 0.2), 0])
        }

        result.meshes.add(Firsts)
        for slot in Slots
        {
            // A slot in ten is empty, and others are deformed, move or mirror their mesh.
            let mesh  = random.nextU32() % 4
            let kind  = random.nextU32() % 10
            let scale = random.nextF32(0.5, 2)
            let center: Shading.F32x3 = [random.nextF32(-4, 4), random.nextF32(-1.5, 2.5), random.nextF32(-5, 5)]
            let flags = (slot << 8) |
                        (random.nextU32() % 4 == 0 ? 1 : 0) |
                        (kind == 1 ? 2 : 0) |
                        (kind == 2 ? 4 : 0)
            result.slots.add([center.x, center.y, center.z, bits(kind == 0 ? None : mesh)])
            result.slots.add([0.3 * scale, 0.35 * scale, 0.3 * scale, bits(flags)])
            // The wind moves one in five past its box.
            result.records.add({model: [[scale, 0.1, 0, 0], [-0.1, scale, 0, 0],
                                        [0, 0.05, scale * 0.9, 0], [center.x, center.y, center.z, 1]],
                                wind: slot % 5 == 0 ? cast(Shading.F32x4, [0, 0, 0.3, 0.1]) : Shading.splat4(0)})
        }

        // The planes of the frustum from the rows of the transform.
        let m = scene.view.viewProjection
        for view in 2
        {
            for axis in 3
            {
                for sign in [1.0_f32, -1]
                {
                    for i in 3
                    {
                        result.planes.add(m[i].w + sign * m[i][axis])
                    }

                    result.planes.add(-(m[3].w + sign * m[3][axis]) + cast(f32, view) * 0.05)
                }
            }
        }

        for row in m
        {
            for i in 4
            {
                result.clip.add(row[i])
            }
        }

        let camera = scene.view.camera
        result.clip.add([camera.x, camera.y, camera.z, 900, 96 * 64])
        result.plant()
        return result
    }

    // Builds the tree: a root with three leaves, of which the last one has fewer slots.
    private mtd plant()
    {
        const Header = 16_u32
        const Nodes  = Leaves + 1
        .tree.add([2_u32, Nodes, Generation, 0, 0, Leaves, 0, 0])
        .tree.resize(Header)
        let slots = Header + Nodes * 8
        for node in Nodes
        {
            let isRoot = node == Leaves
            let first  = isRoot ? 0 : node * 64
            let last   = isRoot ? Slots : Swag.min(first + 64, Slots)
            var low    = Shading.splat3(1e30)
            var high   = Shading.splat3(-1e30)
            for slot in first until last
            {
                low  = Swag.min(low, .slots[slot * 2].xyz - .slots[slot * 2 + 1].xyz)
                high = Swag.max(high, .slots[slot * 2].xyz + .slots[slot * 2 + 1].xyz)
            }

            // The boxes of the leaves would hold everything, so make the last ones smaller, and out of the view or behind a ball.
            let center = (low + high) * 0.5
            let extent = (high - low) * 0.5
            for value in [center.x, center.y, center.z]
            {
                .tree.add(cast #bit (u32, value))
            }

            .tree.add(isRoot ? 0 : slots + first)
            for value in [extent.x, extent.y, extent.z]
            {
                .tree.add(cast #bit (u32, value))
            }

            .tree.add(isRoot ? Leaves : last - first)
        }

        for slot in Slots
        {
            .tree.add(slot)
        }
    }

    // Moves the box of a leaf out of the view.
    mtd hideLeaf(leaf: u32)
    {
        .tree[16 + leaf * 8] = cast #bit (u32, 100.0_f32)
    }

    // Puts a leaf behind the largest ball.
    mtd coverLeaf(leaf: u32)
    {
        for value, i in [-0.75_f32, 0.35, -1.2, 0, 0.05, 0.05, 0.05]
        {
            if i != 3
            {
                .tree[16 + leaf * 8 + i] = cast #bit (u32, value)
            }
        }
    }
}

// What a run of the culling does.
private struct CullCase
{
    phase:      Shading.InstanceCullPhase
    hasTree:    bool
    hasDemand:  bool
    hasHistory: bool
    seeds:      u32     // Room of the gated seeds.
    hasSeeds:   bool
    centers:    bool
    waitingRoot: bool
}

private func wordsOf(bytes: *const Array!{u8})->[..] const u32 => Swag.makeSlice(cast([*] const u32, bytes.toSlice().buffer), bytes.count / 4)

// Culls the instances of a scene.
//
// Returns the instances that the lists hold.
private func cullScene(scene: *const CullScene, screen: *const ScreenScene, run: CullCase, visibility: [..] const u32)->struct {kept: u32, seeds: u32, classic: u32, visibility: Array!{u32}}
{
    const Views   = 2_u32
    const Levels  = 3_u32
    const CameraClassicBuckets = 2 * Levels
    const ClassicBuckets = CameraClassicBuckets + Views * Levels
    let isShadow = run.phase == .ShadowViews
    var push     = Shading.InstanceCullPush{
        slotCount: CullScene.Slots, bucketCount: CullScene.Buckets, phase: run.phase,
        history: (run.hasHistory ? 1 : 0) | (run.centers ? Shading.CullSampleCenters : 0), viewCount: isShadow ? Views : 0,
        levels: 6, viewSize: [ScreenScene.Width, ScreenScene.Height], pyramidSize: [ScreenScene.PyramidWidth, ScreenScene.PyramidHeight]}
    let blocks  = push.blocks()
    let demand  = blocks * 5
    let scratch = demand + CullScene.Primitives * 3
    let lists   = scratch + 2 + 32 + 4 * Views * 2 + 16

    // The input: draws, starts of the lists, buckets of the primitives, frustum.
    var input: Array!{u32}
    for block in blocks
    {
        input.add([block * 3 + 3, 0, block, 0, block * 100])
    }

    for block in blocks
    {
        input.add(lists + block * CullScene.Capacity)
    }

    input.add(CullScene.Targets)
    push.frustum = cast(u32, input.count)
    for value in scene.planes.toSlice()[0 until isShadow ? 48 : 24]
    {
        input.add(cast #bit (u32, value))
    }

    for value in scene.clip
    {
        input.add(cast #bit (u32, value))
    }

    push.demand      = run.hasDemand ? demand : Shading.NoCullDemand
    push.demandWords = CullScene.Primitives * 3
    push.scratch     = scratch

    // The views of the cut: a frame, two shadow views, the primitives, a gate with three levels and the buckets.
    var cut:   Array!{u32}
    var frame: Shading.CutFrame
    let shadowAt    = cast(u32, #sizeof(Shading.CutFrame) / 4)
    let primitiveAt = shadowAt + Views * cast(u32, #sizeof(Shading.CutShadow) / 4)
    let gateAt      = primitiveAt + CullScene.Primitives * cast(u32, #sizeof(Shading.CutPrimitive) / 4)
    let bucketAt    = gateAt + cast(u32, #sizeof(Shading.CutGate) / 4) + Levels * cast(u32, #sizeof(Shading.CutLevel) / 4)
    frame.shadows    = shadowAt
    frame.primitives = primitiveAt
    frame.buckets    = bucketAt
    frame.gatedSeeds = run.seeds
    frame.pixels = 1
    frame.error = 1
    frame.lodEye = [0, 0, 1000]
    frame.toClip[11] = -1
    func addWords!{T}(words: *Array!{u32}, value: T) => words.add(Swag.makeSlice(cast([*] const u32, cast(*const void, ref value)), #sizeof(T) / 4))
    addWords(ref cut, frame)
    for view in Views
    {
        addWords(ref cut, Shading.CutShadow{pixels: 40, classic: CameraClassicBuckets + view * Levels, classicError: 4, levelBit: view})
    }

    for primitive in CullScene.Primitives
    {
        let isGated = primitive == 3
        addWords(ref cut, Shading.CutPrimitive{mesh: isGated and run.waitingRoot ? Shading.CutNone : 0, shadow: 0, gates: isGated ? [gateAt, gateAt] : [Shading.CutNone, Shading.CutNone], classic: [0, Levels]})
    }

    const HeaderWords = 12_u32
    const SeedRoom    = 700_u32
    let seedsAt    = HeaderWords + cast(u32, #sizeof(Shading.CutWork) / 4)
    let feedbackAt = seedsAt + SeedRoom * 3
    let countsAt   = feedbackAt + 8
    let drawsAt    = countsAt + ClassicBuckets
    const DrawRoom = 300_u32
    addWords(ref cut, Shading.CutGate{levels: Levels, resident: 1, feedback: feedbackAt})
    for level in Levels
    {
        addWords(ref cut, Shading.CutLevel{error: 0.01 + cast(f32, level) * 0.012, indices: 300 - level * 90, first: level * 1000})
    }

    for bucket in ClassicBuckets
    {
        // One command draws all the casters of a bucket of the last view, and counts them as its instances.
        let start = drawsAt + bucket * DrawRoom * 7
        if bucket >= CameraClassicBuckets + (Views - 1) * Levels
        {
            addWords(ref cut, Shading.CutBucket{start + 1, start, start + 5, DrawRoom})
        }
        else
        {
            addWords(ref cut, Shading.CutBucket{countsAt + bucket, start, start + DrawRoom * 5, DrawRoom})
        }
    }

    push.seedBase     = HeaderWords
    push.seedCapacity = run.hasSeeds ? SeedRoom : 0
    push.cutViews     = 3

    // The output starts with the draws that the reset copies.
    var output: Array!{u32}
    output.resize(cast(u64, lists) + blocks * CullScene.Capacity)
    for i in cast(u64, blocks) * 5
    {
        output[i] = input[i]
    }

    var kept, classic: u32
    var result:        #returntype
    result.visibility.add(visibility)
    var seeded: Array!{u32}
    seeded.resize(cast(u64, drawsAt) + ClassicBuckets * DrawRoom * 7)
    for step in run.hasTree ? 2_u32 : 1
    {
        var trial: StageTrial
        trial.add(scene.records.toSlice())
        trial.add(scene.slots.toSlice())
        trial.add(scene.boxes.toSlice())
        trial.add(scene.meshes.toSlice())
        trial.add(input.toSlice())
        trial.add(output.toSlice())
        trial.add(seeded.toSlice())
        trial.add(cut.toSlice())
        trial.add(scene.tree.toSlice())
        trial.add(result.visibility.toSlice())
        let pyramid = pyramidOf(screen, 6)
        trial.addLevels(ScreenScene.PyramidWidth, ScreenScene.PyramidHeight, 6, .Rgba32Float, pyramid.toSlice())
        push.tree = run.hasTree ? 0 : Shading.NoCullTree
        push.step = run.hasTree ? 1 - step : 0

        // The second dispatch has the leaves that the first one kept.
        var groups: [3] u32 = [CullScene.Slots / 64 + 1, isShadow ? Views : 1, 1]
        if run.hasTree
        {
            groups = step == 0 ? [1, isShadow ? Views : 1, 1] : [output[scratch + 2], 1, 1]
        }

        trial.run!{Shading.InstanceCullPush}(Renderer.instanceCullShaders(1), push, func(push: *Shading.InstanceCullPush, tables: [..] const u32)
        {
            push.drawTable  = tables[0]
            push.cullTable  = tables[1]
            push.boxes      = tables[2]
            push.meshes     = tables[3]
            push.input      = tables[4]
            push.output     = tables[5]
            push.seeds      = tables[6]
            push.cutTable   = tables[7]
            push.tree       = push.tree == Shading.NoCullTree ? push.tree : tables[8]
            push.visibility = tables[9]
            push.pyramid    = tables[10]
            push.sampler    = tables[11]
        }, groups)

        output.clear()
        output.add(wordsOf(ref trial.results[5]))
        seeded.clear()
        seeded.add(wordsOf(ref trial.results[6]))
        result.visibility.clear()
        result.visibility.add(wordsOf(ref trial.results[9]))
    }

    for block in blocks
    {
        kept += output[block * 5 + 1]
    }

    for bucket in ClassicBuckets
    {
        let isInstanced = bucket >= CameraClassicBuckets + (Views - 1) * Levels
        classic += seeded[isInstanced ? drawsAt + bucket * DrawRoom * 7 + 1 : countsAt + bucket]
    }

    if not isShadow and classic
    {
        // With no camera seeds left, a distant instance still takes level two.
        for bucket in CameraClassicBuckets where bucket % Levels != Levels - 1
        {
            Swag.require(seeded[countsAt + bucket] == 0)
        }
    }

    if isShadow
    {
        if run.waitingRoot
        {
            Swag.require(seeded[9] == 0)
        }

        // A regular shadow uses the finest resident level. The virtual view's
        // error also admits the coarsest level, in that view's own buckets.
        for view in Views
        {
            let first    = CameraClassicBuckets + view * Levels
            let expected = 1 + view
            for level in Levels
            {
                let bucket      = first + level
                let isInstanced = view == Views - 1
                let commands    = drawsAt + bucket * DrawRoom * 7
                let draws       = seeded[isInstanced ? commands + 1 : countsAt + bucket]
                if level == expected
                {
                    Swag.require(draws > 0, Format.toString("no classic casters for shadow view % at level %", view, level))
                    for draw in isInstanced ? 1_u32 : draws
                    {
                        Swag.require(seeded[commands + draw * 5] == 300 - level * 90 and
                                     seeded[commands + draw * 5 + 2] == level * 1000 and
                                     seeded[commands + draw * 5 + 4] == draw)
                    }
                }
                else
                {
                    Swag.require(draws == 0)
                }
            }
        }
    }

    result.kept    = kept
    result.seeds   = seeded[HeaderWords]
    result.classic = classic
    return result
}

// Sorts records of a few words.
private func sortRecords(words: [*] u32, count, stride: u32)
{
    var copy: Array!{u32}
    copy.add(Swag.makeSlice(words, count * stride))
    var order: Array!{u32}
    for i in count
    {
        order.add(i)
    }

    let all = copy.toSlice().buffer
    Slice.sort(order.toSlice(), func|all, stride|(a, b)
    {
        for i in stride
        {
            if all[a * stride + i] != all[b * stride + i]
            {
                return all[a * stride + i] <=> all[b * stride + i]
            }
        }

        return 0
    })

    for index, i in order
    {
        for word in stride
        {
            words[i * stride + word] = all[index * stride + word]
        }
    }
}

// Subpixel boxes on the boundary of four pixels have no sample. The same
// boxes shifted by half a pixel must all survive, also through the tree.
#test
{
    let screen = ScreenScene.create()
    var scene = CullScene.create(ref screen)
    for i in 16
    {
        scene.clip[i] = i % 5 == 0 ? 1 : 0
    }

    for slot in CullScene.Slots
    {
        scene.slots[2 * slot] = [0, 0, 0, 0]
        scene.slots[2 * slot + 1] = [0.0001, 0.0001, 0.0001, 0]
    }

    for tree in [false, true]
    {
        let run = CullCase{phase: .FrustumOnly, hasTree: tree, centers: true}
        scene.clip[12] = 0
        scene.clip[13] = 0
        let empty = cullScene(ref scene, ref screen, run, [0])
        Swag.require(not empty.kept)
        scene.clip[12] = 1_f32 / ScreenScene.Width
        scene.clip[13] = 1_f32 / ScreenScene.Height
        let full = cullScene(ref scene, ref screen, run, [0])
        Swag.require(full.kept == CullScene.Slots)
    }
}

// The culling against the frustum, in the two phases of occlusion, and for shadow views, over the slots and through the tree.
#test
{
    let screen = ScreenScene.create()
    var scene  = CullScene.create(ref screen)
    for hasTree in [false, true]
    {
        if hasTree
        {
            scene.coverLeaf(1)
        }

        const Nodes = 1024_u32
        var before: Array!{u32}
        before.resize(Nodes + 8)
        for slot in CullScene.Slots
        {
            before[slot] = slot % 3 == 0 ? 0 : (slot << 8) | 1
        }

        // The frame before hid the first leaf.
        before[Nodes] = CullScene.Generation * 2
        let all    = cullScene(ref scene, ref screen, {phase: .FrustumOnly, hasTree: hasTree, hasDemand: true, hasSeeds: true, seeds: 600}, before.toSlice())
        let first  = cullScene(ref scene, ref screen, {phase: .First, hasTree: hasTree, hasHistory: true, hasSeeds: true}, before.toSlice())
        let start  = cullScene(ref scene, ref screen, {phase: .First, hasTree: hasTree}, before.toSlice())
        let second = cullScene(ref scene, ref screen, {phase: .Second, hasTree: hasTree, hasHistory: true, hasDemand: true}, before.toSlice())
        let shadow = cullScene(ref scene, ref screen, {phase: .ShadowViews, hasTree: hasTree, hasSeeds: true}, before.toSlice())
        let waiting = cullScene(ref scene, ref screen, {phase: .ShadowViews, hasTree: hasTree, hasSeeds: true, seeds: 600, waitingRoot: true}, before.toSlice())
        Swag.require(waiting.classic == shadow.classic and waiting.seeds == shadow.seeds)
        let counts = Format.toString("%, %, %, % and % instances, % and % seeds, % and % classic", all.kept, first.kept, start.kept, second.kept, shadow.kept, all.seeds, first.seeds, first.classic, shadow.classic)
        Swag.require(all.kept > 60 and start.kept == all.kept and first.kept > 10 and first.kept < all.kept, counts)
        Swag.require(second.kept > 10 and second.kept / 2 < all.kept - first.kept and shadow.kept > 30, counts)
        Swag.require(all.seeds > 20 and
                     all.classic == 0 and
                     first.seeds > 10 and
                     first.seeds < all.seeds and
                     first.classic > 5 and
                     shadow.classic > 5,
                     counts)
    }

    // A leaf out of the view leaves its slots out.
    scene.hideLeaf(0)
    let less = cullScene(ref scene, ref screen, {phase: .FrustumOnly, hasTree: true}, [0])
    Swag.require(less.kept > 10)
}

// The reset copies the draws, then empties the demand, the counts and the dispatches, or folds the count of a level.
#test
{
    var input:  Array!{u32}
    var output: Array!{u32}
    for i in 256_u32
    {
        input.add(i * 7)
        output.add(i * 70000)
    }

    for step in [0_u32, 1, 2, 3]
    {
        for hasDemand in [false, true]
        {
            var trial: StageTrial
            trial.add(input.toSlice())
            trial.add(output.toSlice())
            let push = Shading.InstanceCullPush{slotCount: 60, base: 3, demand: hasDemand ? 70 : Shading.NoCullDemand, demandWords: 24, scratch: step == 0 and hasDemand ? Shading.NoCullCounter : 130, step: step}
            trial.run!{Shading.InstanceCullPush}(Renderer.instanceCullShaders(0), push, func(push: *Shading.InstanceCullPush, tables: [..] const u32)
            {
                push.input  = tables[0]
                push.output = tables[1]
            }, [2, 1, 1])
        }
    }
}
