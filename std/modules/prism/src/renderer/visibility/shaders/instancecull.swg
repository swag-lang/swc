#global internal
#global namespace Shading

// Culls the instances of a frame into the lists of its buckets, against the frustum, and against the depth of what the frame drew
// first.
//
// Each visible primitive that has a bucket takes the next place of its list, and counts one more instance in the indirect draw of
// the bucket. An instance out of one plane is skipped, and one that crosses a plane and has several primitives tests the box of
// each. The CPU keeps the deformed instances. The arithmetic of the frustum is that of the CPU, without a fused operation.
//
// With occlusion, there are two phases. The first one keeps the instances that the frame before marked visible, which the depth
// prepass draws. Then the pyramid of its depth is built, and the second one tests each instance of the frustum against it: it writes
// the visibility of each slot, and appends each visible instance that the first phase did not draw to its bucket and to the second
// list of the bucket, for a second prepass. A hidden instance is behind what is drawn, so no pixel changes. A visibility has the
// generation of the slot with its low bit set, so that an instance that takes the slot of another one starts hidden.
//
// The culling of the shadow views tests the slots against the frustum of several views at once, one row of the dispatch for each,
// and fills their own buckets. It leaves the instances that move to the CPU, which draws them apart from the casters at rest.
//
// A primitive whose bucket is `Seed` is cut on the GPU ([[CutSeed]]): each instance that the frustum keeps appends a seed, and raises
// the dispatch that resolves the views of the cut to cover it. The cut then tests its clusters against the pyramid itself, so the
// first phase seeds each instance except previously hidden gated instances with a second G-buffer list.
// Those that reappear draw a resident level until the next cut. The seeds of the gated views have the room that the frames
// before asked for. An instance that finds none selects a resident level by projected error.
//
// With the tree of [[Prism.InstanceTree]], each dispatch tests the children of the nodes that the one before kept, one workgroup for
// each node, from the root to the leaves, whose children are the slots. The first dispatch has the root, once for each shadow view,
// and the others are indirect. A node out of the frustum, or hidden, leaves its subtree out. In the second phase of occlusion a node
// also has a visibility: one that it hid keeps the slots below it hidden for the first phase of the next frame, whatever theirs, which
// the second phase did not test.
//
// With `demand`, the pass measures each primitive that it keeps for the streaming: the most pixels that one unit covers, then the
// sum of the share of the screen of its instances.
struct InstanceCullPush
{
    drawTable:    u32                     // Descriptors of the draw records,
    cullTable:    u32                     // of the box, the mesh and the flags of each slot,
    boxes:        u32                     // of the local box of each primitive,
    meshes:       u32                     // of the first primitive of each mesh, then their count,
    input:        ConstElements!{u32}     // of the culling input of the frame,
    output:       Elements!{u32}          // and of its culled buffer.
    slotCount:    u32                     // Slots to cull, or words that the reset copies.
    bucketCount:  u32
    frustum:      u32     // Word of the input of the planes of the frustum, then of the transform to clip and of the eye.
    visibility:   Elements!{u32}     // Descriptor of the visibility of each slot, with occlusion.
    phase:        InstanceCullPhase
    history:      u32     // Valid previous visibility and optional occlusion measurement flags.
    pyramid:      u32     // Depth pyramid, for the second phase,
    sampler:      u32     // and its sampler.
    levels:       u32
    viewCount:    u32       // Shadow views, one row of the dispatch for each.
    viewSize:     U32x2     // Pixels of the depth that the pyramid reduces,
    pyramidSize:  U32x2     // and texels of its first level.
    base:         u32       // Word of the output of the indirect draws.
    demand:       u32 = NoCullDemand     // Word of the output of the demand of each primitive.
    demandWords:  u32
    seedBase:     u32                     // Word of the cut buffer of its work.
    seedCapacity: u32                     // Seeds that it holds, zero when the frame has none.
    cutViews:     u32                     // Views of the cut that the CPU wrote, before the seeded ones.
    seeds:        u32                     // Descriptors of the cut buffer,
    cutTable:     u32                     // and of the views of the cut,
    cutFrame:     u32                     // whose frame starts at this word.
    tree:         u32 = NoCullTree        // Descriptor of the tree of boxes over the slots.
    scratch:      u32 = NoCullCounter     // Word of the output of the counts of the tests, then of the lists of the tree.
    step:         u32                     // Tree level or first slot of a flat dispatch. For the reset, one empties the counts, and more folds a level.
}

enum InstanceCullPhase: u32
{
    FrustumOnly
    First           // Of occlusion: the instances visible in the frame before,
    Second          // then each instance, against the pyramid of the first one.
    ShadowViews     // The frustum of each shadow view.
}

impl InstanceCullPush
{
    // Returns the blocks of indirect draws that the pass fills: one for the buckets, two with occlusion, or one for each shadow view.
    mtd const blocks()->u32
    {
        switch .phase
        {
        case .FrustumOnly: return .bucketCount
        case .ShadowViews: return .bucketCount * .viewCount
        default: return .bucketCount * 2
        }
    }
}

const NoCullDemand  = 0xFFFFFFFF_u32
const NoCullTree    = 0xFFFFFFFF_u32
const NoCullCounter = 0xFFFFFFFF_u32
const CullHistoryValid = 1_u32
const CullMeasureHidden = 2_u32
const CullSampleCenters = 4_u32

// What the input has in place of the bucket of a primitive, besides `CutNone`.
const DemandOnly = 0xFFFFFFFE_u32     // It is only measured.
const Seed       = 0xFFFFFFFD_u32     // The cut of the clusters draws it.

// Flags of a slot. The higher bits are its generation.
const SlotMirrored = 1_u32
const SlotDeformed = 2_u32
const SlotMoving   = 4_u32

// Levels that the start of the lists of the tree has room for, and words of the counts before it.
private const TreeLevels = 8_u32
private const TreeCounts = 2_u32

// Workgroups in a row of a dispatch: the fewest that Vulkan allows. A level that keeps more nodes has its count folded.
const GroupRow  = 65535_u32
const FoldLevel = 2_u32

// Elements of the tree before its nodes, of two elements each. A node of a list has the bit when the second phase of the frame before
// hid it, or a node above it.
private const TreeHeader = 4_u32
private const HiddenBit  = 0x80000000_u32

// Words of the demand of a primitive, and fixed-point units per screen of coverage.
// With 24 fractional bits, small boxes survive rounding before the two-word sum.
const DemandWords  = 3_u32
const CompactDemandWords = 4_u32
const CoverageUnit = 16_777_216.0_f32

// The planes of a view in the input: normal, then distance.
struct CullPlanes
{
    values: [24] f32
}

// The camera in the input.
struct CullCamera
{
    planes: CullPlanes
    toClip: [16] f32     // Rows of the transform from world to clip, which the second phase projects the boxes with.
    eye:    [3] f32      // What the demand is measured with: the eye,
    pixels: f32          // the pixels that one unit covers at a distance of one,
    area:   f32          // and the pixels of the output.
}

private const PlaneWords = cast(u32, #sizeof(CullPlanes) / 4)
private const ClipWord   = cast(u32, #offsetof(CullCamera.toClip) / 4)
private const EyeWord    = cast(u32, #offsetof(CullCamera.eye) / 4)
private const AreaWord   = cast(u32, #offsetof(CullCamera.area) / 4)

// How a box is against the planes of the frustum.
private enum Containment: u32
{
    Outside
    Partial
    Inside
}

// The arguments of an indexed indirect draw.
private struct IndexedDraw
{
    indices:   u32
    instances: u32
    first:     u32
    vertex:    u32
    instance:  u32
}

// Copies the indirect draws of the buckets, without an instance, from the input of the frame, and empties the demand, the counts and the
// dispatches of the tree. Or folds the count of a level of the tree into rows of workgroups.
#[Swag.Shader.Compute(64)]
func resetInstances(push: InstanceCullPush)
{
    let word   = Swag.Shader.globalInvocationId().x
    let output = push.output.items()
    if push.step >= FoldLevel
    {
        if word == 0
        {
            let level = push.scratch + TreeCounts + (push.step - FoldLevel) * 4
            let count = output[level]
            output[level]     = Swag.min(count, GroupRow)
            output[level + 1] = (count + GroupRow - 1) / GroupRow
            output[level + 3] = count
        }

        return
    }

    if word < push.slotCount
    {
        output[push.base + word] = push.input[word]
    }
    else if push.demand != NoCullDemand and word < push.slotCount + push.demandWords
    {
        output[push.demand + word - push.slotCount] = 0
    }

    if push.scratch == NoCullCounter
    {
        return
    }

    if word == 0 and push.history & CullMeasureHidden != 0
    {
        output[push.scratch - 1] = 0
    }

    if word < TreeCounts and push.step == 1
    {
        output[push.scratch + word] = 0
    }

    if word < TreeLevels * 4
    {
        output[push.scratch + TreeCounts + word] = word % 4 == 0 ? 0 : 1
    }
}

private impl InstanceCullPush
{
    mtd const frustumVector(word: u32)->F32x4 => vectorAt(.input.items(), .frustum + word)

    // Tells how a box is against the planes of a view.
    #[Swag.StrictFloat]
    mtd const classify(view: u32, center, extent: F32x3)->Containment
    {
        if extent.x < 0
        {
            return .Outside
        }

        var isPartial = false
        for i in 6_u32
        {
            let plane  = .frustumVector(view * PlaneWords + i * 4)
            let reach  = Swag.abs(plane.x) * extent.x + Swag.abs(plane.y) * extent.y + Swag.abs(plane.z) * extent.z
            let offset = plane.x * center.x + plane.y * center.y + plane.z * center.z - plane.w
            if offset + reach < 0
            {
                return .Outside
            }

            if offset - reach < 0
            {
                isPartial = true
            }
        }

        if .history & CullSampleCenters != 0 and .missesSamples(center, extent)
        {
            return .Outside
        }

        return isPartial ? .Partial : .Inside
    }

    // Test a spatial node before emitting its children, seeds or indirect
    // draws. Project the box as an interval about its center. Bound the
    // change of x/w and y/w with the smallest possible positive w.
    #[Swag.StrictFloat]
    mtd const missesSamples(center, extent: F32x3)->bool
    {
        let x = .frustumVector(ClipWord)
        let y = .frustumVector(ClipWord + 4)
        let z = .frustumVector(ClipWord + 8)
        let t = .frustumVector(ClipWord + 12)
        let clip = center.x * x + center.y * y + center.z * z + t
        let guard = extent + Swag.abs(center) * 0.000002
        let radius = guard.x * Swag.abs(x) + guard.y * Swag.abs(y) + guard.z * Swag.abs(z) + Swag.abs(t) * 0.000002
        if clip.w <= radius.w
        {
            return false
        }

        let scale = cast(F32x2, .viewSize) * 0.5
        let ndc = clip.xy / clip.w
        let span = (radius.xy + Swag.abs(ndc) * radius.w) * scale / (clip.w - radius.w)
        let pixel = (ndc + 1) * scale
        // Keep any possible hit after rasterizer subpixel rounding.
        let distance = Swag.abs(pixel - Swag.floor(pixel) - 0.5)
        return distance.x > span.x + 0.0625 or distance.y > span.y + 0.0625
    }

    // Tells whether a box is wholly behind the depth of the first phase.
    mtd const isHidden(center, extent: F32x3)->bool
    {
        let x   = .frustumVector(ClipWord)
        let y   = .frustumVector(ClipWord + 4)
        let z   = .frustumVector(ClipWord + 8)
        let t   = .frustumVector(ClipWord + 12)
        var box = ProjectedBox{low: [1, 1], high: [-1, -1], nearest: 1}
        for corner in 8_u32
        {
            let side: F32x3 = [corner & 1 != 0 ? extent.x : -extent.x, corner & 2 != 0 ? extent.y : -extent.y, corner & 4 != 0 ? extent.z : -extent.z]
            let place       = center + side
            if not box.add(place.x * x + place.y * y + place.z * z + t)
            {
                return false
            }
        }

        let pyramid = DepthPyramid{.pyramid, cast(s32, .levels), cast(S32x2, .viewSize), cast(S32x2, .pyramidSize)}
        let hidden = pyramid.hides(ref box)
        if hidden and .history & CullMeasureHidden != 0
        {
            discard Swag.Shader.atomicOr(ref .output[.scratch - 1], 1)
        }

        return hidden
    }

    // Raises the demand of a primitive with a placed box, as [[Prism.Renderer.screenMeasure]] measures a draw.
    mtd const measure(primitive: u32, model: Columns4x4, box: LodBox)
    {
        if box.extent.x < 0
        {
            return
        }

        let view           = .frustumVector(EyeWord)
        let area           = cast #bit (f32, .input[.frustum + AreaWord])
        let pixels         = view.w
        let offset         = box.center - view.xyz
        let radius         = Swag.vecLength(box.extent)
        let forward: F32x4 = [.frustumVector(ClipWord).w, .frustumVector(ClipWord + 4).w, .frustumVector(ClipWord + 8).w, 0]
        let nearest        = Swag.max(lodDistance(offset, box.extent, forward), 0.0001)
        let span           = pixels * radius / Swag.max(Swag.vecLength(offset), radius)
        let scale          = pixels * lodStretch(model[0].xyz, model[1].xyz, model[2].xyz) / nearest
        let coverage       = Swag.min(Pi * span * span / area, 1)
        let output         = .output.items()
        let word           = .demand + primitive * DemandWords
        discard Swag.Shader.atomicMax(ref output[word], cast #bit (u32, scale))

        // Only the invocation that passes 32 bits carries into the high word.
        let units = cast(u32, coverage * CoverageUnit + 0.5)
        let prior = Swag.Shader.atomicAdd(ref output[word + 1], units)
        if prior + #wrap units < prior
        {
            discard Swag.Shader.atomicAdd(ref output[word + 2], 1)
        }
    }

    // A crowded seed buffer must not make distant instances draw near detail.
    // Use the same projected error as the gated cluster traversal.
    #[Swag.StrictFloat]
    mtd const appendClassic(slot, primitive, mirrored, view: u32)
    {
        let cut      = bufferAt!{u32}(.cutTable)
        let output   = writableAt!{u32}(.seeds)
        let frame    = recordAt!{CutFrame}(cut, .cutFrame)
        let seeding  = recordAt!{CutPrimitive}(cut, frame.primitives + primitive * cast(u32, #sizeof(CutPrimitive) / 4))
        let gateWord = seeding.gates[view == 0 ? 1 : 0]
        var bucket   = view == 0 ? seeding.classic[mirrored] : seeding.shadow
        if gateWord == CutNone or bucket == CutNone
        {
            return
        }

        const LevelWords = cast(u32, #sizeof(CutLevel) / 4)
        let gate   = recordAt!{CutGate}(cut, gateWord)
        let first  = gateWord + cast(u32, #sizeof(CutGate) / 4)
        var level  = gate.resident
        var offset = 0.0_f32
        if view == 0 and frame.error > 0 and gate.extent[0] >= 0
        {
            let location = drawRecordLocation(.drawTable, slot)
            let draws = bufferAt!{F32x4}(location.x)
            var model: Columns4x4
            for i in 4_u32
            {
                model[i] = draws[location.y * DrawRecordVectors + i]
            }

            let local = LodBox{[gate.center[0], gate.center[1], gate.center[2]], [gate.extent[0], gate.extent[1], gate.extent[2]]}
            let box = placeBox(local, model)
            let eye: F32x3 = [frame.lodEye[0], frame.lodEye[1], frame.lodEye[2]]
            let forward: F32x4 = [frame.toClip[3], frame.toClip[7], frame.toClip[11], 0]
            let depth = Swag.max(lodDistance(box.center - eye, box.extent, forward), 0.0001)
            let pixels = frame.pixels * lodStretch(model[0].xyz, model[1].xyz, model[2].xyz) / depth
            var candidate = gate.levels - 1
            while candidate > level and recordAt!{CutLevel}(cut, first + candidate * LevelWords).error * pixels > frame.error
            {
                candidate -= 1
            }

            level = Swag.max(level, candidate)
        }
        else if view != 0
        {
            let shadow = recordAt!{CutShadow}(cut, frame.shadows + (view - 1) * cast(u32, #sizeof(CutShadow) / 4))
            let location = drawRecordLocation(.drawTable, slot)
            let model    = bufferAt!{F32x4}(location.x)
            let vector   = location.y * DrawRecordVectors
            let scale    = lodStretch(model[vector].xyz, model[vector + 1].xyz, model[vector + 2].xyz)
            bucket = shadow.classic + gate.classic

            // A level of a virtual shadow map is orthographic. Even here, use its usual tolerance: it then needs no draw of the finest
            // level for each page.
            if shadow.levelBit != 0
            {
                let error     = shadow.classicError
                let pixels    = shadow.pixels * scale
                var candidate = gate.levels - 1
                while candidate > level and (error == 0 or recordAt!{CutLevel}(cut, first + candidate * LevelWords).error * pixels > error)
                {
                    candidate -= 1
                }

                level = Swag.max(level, candidate)
            }

            offset = recordAt!{CutLevel}(cut, first + level * LevelWords).error * scale
        }

        // The count of these instances fits in 31 bits, and the last one tells that a shadow lacks room: a camera that does must not drop
        // the cache of the shadows.
        const Unseeded = 9_u32
        let waiting = view != 0 and seeding.mesh == CutNone
        if not waiting and .phase != .Second
        {
            discard Swag.Shader.atomicAdd(ref output[Unseeded], 1)
        }

        if view != 0 and not waiting
        {
            // Mark the primitive even when its draw does not fit, so that the CPU drops only the pages that it covers.
            let feedback = recordTo!{CutFeedback}(output, gate.feedback)
            let shadow   = recordAt!{CutShadow}(cut, frame.shadows + (view - 1) * cast(u32, #sizeof(CutShadow) / 4))
            discard Swag.Shader.atomicAdd(ref feedback.overflow, 1)
            discard Swag.Shader.atomicOr(ref feedback.lacksRoom, shadow.levelBit)
            discard Swag.Shader.atomicOr(ref output[Unseeded], 0x80000000)
        }

        if .phase == .Second
        {
            bucket += frame.lateClassic
        }

        let target = recordAt!{CutBucket}(cut, frame.buckets + (bucket + level) * 4)
        let draw   = Swag.Shader.atomicAdd(ref output[target.count], 1)
        if draw >= target.capacity
        {
            if target.isInstanced()
            {
                discard Swag.Shader.atomicAdd(ref output[target.count], 0xFFFFFFFF)
            }

            return
        }

        let drawn = recordAt!{CutLevel}(cut, first + level * LevelWords)
        if target.isInstanced()
        {
            output[target.commands]     = drawn.indices
            output[target.commands + 2] = drawn.first
        }
        else
        {
            deref recordTo!{IndexedDraw}(output, target.commands + draw * 5) = {drawn.indices, 1, drawn.first, 0, draw}
        }

        output[target.slots + draw] = slot
        if view != 0
        {
            output[target.slots + target.capacity + draw] = cast #bit (u32, offset)
        }
    }

    // Gives an instance to the cut, and raises the dispatch that resolves the views to cover it.
    //
    // An instance of a gated primitive takes a seed within the room of the gated views. The seeds past it have room for each instance of the
    // others.
    mtd const appendSeed(slot, primitive, mirrored, view: u32)
    {
        let cut     = bufferAt!{u32}(.cutTable)
        let output  = writableAt!{u32}(.seeds)
        let frame   = recordAt!{CutFrame}(cut, .cutFrame)
        let seeding = recordAt!{CutPrimitive}(cut, frame.primitives + primitive * cast(u32, #sizeof(CutPrimitive) / 4))
        // Shadow-only classic runs have no resident cluster root yet.
        if view != 0 and seeding.mesh == CutNone
        {
            .appendClassic(slot, primitive, mirrored, view)
            return
        }

        let work    = recordTo!{CutWork}(output, .seedBase)
        var hasRoom = seeding.gates[view == 0 ? 1 : 0] == CutNone or Swag.Shader.atomicAdd(ref work.gatedSeeds, 1) < frame.gatedSeeds
        var seed    = 0_u32
        if hasRoom
        {
            seed    = Swag.Shader.atomicAdd(ref work.seeds, 1)
            hasRoom = seed < .seedCapacity
        }

        if not hasRoom
        {
            .appendClassic(slot, primitive, mirrored, view)
            return
        }

        deref recordTo!{CutSeed}(output, .seedBase + cast(u32, #sizeof(CutWork) / 4) + seed * 3) = {slot, primitive * 2 + mirrored, view}
        let groups = (.cutViews + seed + 64) / 64
        discard Swag.Shader.atomicMax(ref work.setup[0], Swag.min(groups, GroupRow))
        if groups > GroupRow
        {
            discard Swag.Shader.atomicMax(ref work.setup[1], (groups + GroupRow - 1) / GroupRow)
        }
    }

    // Appends the primitives of an instance that the frustum keeps to the lists of their buckets, and measures them.
    //
    // `isLate` also appends them to the second lists. An instance that is not drawn, in the first phase, only seeds the cut.
    mtd const append(view, slot, mesh, flags: u32, containment: Containment, isLate, isDrawn: bool)
    {
        let input     = .input.items()
        let output    = .output.items()
        let first     = bufferAt!{u32}(.meshes)[mesh]
        let end       = bufferAt!{u32}(.meshes)[mesh + 1]
        let hasTests  = containment == .Partial and end - first > 1
        let hasDemand = .demand != NoCullDemand
        let mirrored  = flags & SlotMirrored
        let isShadow  = .phase == .ShadowViews
        let blocks    = .blocks()
        let lists     = blocks * 5
        var model:     Columns4x4
        var windReach: f32
        if hasTests or hasDemand
        {
            let location = drawRecordLocation(.drawTable, slot)
            let draws    = bufferAt!{F32x4}(location.x)
            let first    = location.y * DrawRecordVectors
            let response = draws[first + 8]
            windReach = deformationReach(response, draws[first + 4])
            for i in 4_u32
            {
                model[i] = draws[first + i]
            }
        }

        for primitive in first until end
        {
            let bucket = input[lists + blocks + primitive * 2 + mirrored]
            if bucket == CutNone or (bucket != Seed and not isDrawn)
            {
                continue
            }

            if hasTests or hasDemand
            {
                var box = LodBox{bufferAt!{F32x4}(.boxes)[primitive * 2].xyz, bufferAt!{F32x4}(.boxes)[primitive * 2 + 1].xyz}
                if box.extent.x >= 0
                {
                    box.extent += windReach
                    box        = placeBox(box, model)
                }

                if hasTests and .classify(view, box.center, box.extent) == .Outside
                {
                    continue
                }

                if hasDemand and (bucket != Seed or not isLate)
                {
                    .measure(primitive, model, box)
                }
            }

            if bucket == DemandOnly
            {
                continue
            }

            if bucket == Seed
            {
                if not isShadow and (not isDrawn or isLate)
                {
                    let cut = bufferAt!{u32}(.cutTable)
                    let frame = recordAt!{CutFrame}(cut, .cutFrame)
                    let seeding = recordAt!{CutPrimitive}(cut, frame.primitives + primitive * cast(u32, #sizeof(CutPrimitive) / 4))
                    if frame.lateClassic and seeding.gates[1] != CutNone and seeding.classic[mirrored] != CutNone
                    {
                        if isLate
                        {
                            .appendClassic(slot, primitive, mirrored, 0)
                        }

                        continue
                    }

                    if isLate
                    {
                        continue
                    }
                }

                .appendSeed(slot, primitive, mirrored, isShadow ? view + 1 : 0)
                continue
            }

            let list  = view * .bucketCount + bucket
            let place = Swag.Shader.atomicAdd(ref output[.base + list * 5 + 1], 1)
            output[input[lists + list] + place] = slot
            if isLate
            {
                let second = list + .bucketCount
                let entry  = Swag.Shader.atomicAdd(ref output[.base + second * 5 + 1], 1)
                output[input[lists + second] + entry] = slot
            }
        }
    }

    // Tests an instance slot. `wasHidden` tells that the second phase of the frame before hid a node above it, whose slots the first phase does
    // not draw.
    mtd const testSlot(view, slot: u32, wasHidden: bool)
    {
        if slot >= .slotCount
        {
            return
        }

        if .scratch != NoCullCounter
        {
            discard Swag.Shader.atomicAdd(ref .output[.scratch], 1)
        }

        let record      = cullRecordAt(.cullTable, slot)
        let box         = record.center
        let extent      = record.extent
        let mesh        = cast #bit (u32, box.w)
        let flags       = cast #bit (u32, extent.w)
        let isShadow    = .phase == .ShadowViews
        let isLive      = mesh != CutNone and flags & SlotDeformed == 0 and (not isShadow or flags & SlotMoving == 0)
        let containment = isLive ? .classify(view, box.xyz, extent.xyz) : .Outside

        // The first phase draws what was visible in the frame before, and everything without a history.
        let key     = (flags & SlotGeneration) | 1
        let isFirst = .phase == .FrustumOnly or
                      isShadow or
                      .history & CullHistoryValid == 0 or
                      (.visibility[slot] == key and not wasHidden)
        if .phase == .Second
        {
            let isVisible = containment != .Outside and not .isHidden(box.xyz, extent.xyz)
            .visibility[slot] = isVisible ? key : 0
            if isVisible and not isFirst
            {
                .append(view, slot, mesh, flags, containment, true, true)
            }
        }
        else if containment != .Outside and (isFirst or .seedCapacity != 0)
        {
            .append(view, slot, mesh, flags, containment, false, isFirst)
        }
    }
}

#[Swag.Shader.Compute(64)]
func cullInstances(push: InstanceCullPush)
{
    if push.tree == NoCullTree
    {
        let place = Swag.Shader.globalInvocationId()
        push.testSlot(push.phase == .ShadowViews ? place.y : 0, push.step + place.x, false)
        return
    }

    // The workgroup has the children of one node: the root, or the next node that the level above kept.
    let output    = push.output.items()
    let words     = bufferAt!{u32}(push.tree)
    let nodes     = bufferAt!{F32x4}(push.tree)
    let group     = Swag.Shader.workgroupId()
    let level     = push.step
    let levels    = push.scratch + TreeCounts
    let lists     = levels + TreeLevels * 4
    let share     = Swag.max(push.viewCount, 1) * 2
    var parent    = words[1] - 1
    var wasHidden = false
    var view      = group.y
    if level + 1 < words[0]
    {
        let index = group.y * GroupRow + group.x
        if group.y != 0 and index >= output[levels + level * 4 + 3]
        {
            return
        }

        let entry = lists + words[4 + level] * share + index * 2
        let kept  = output[entry]
        parent    = kept & ~HiddenBit
        wasHidden = kept & HiddenBit != 0
        view      = output[entry + 1]
    }

    let node  = nodes[TreeHeader + parent * 2]
    let child = Swag.Shader.localInvocationId().x
    if child >= cast #bit (u32, nodes[TreeHeader + parent * 2 + 1].w)
    {
        return
    }

    // Only the shadow views have planes and buckets of their own.
    let isShadow = push.phase == .ShadowViews
    let planes   = isShadow ? view : 0
    let tested   = cast #bit (u32, node.w) + child
    if level == 0
    {
        push.testSlot(planes, words[tested], wasHidden)
        return
    }

    // A node of the level below stays when the view has it and, in the second phase, when it is not hidden. That phase writes its visibility for
    // the next frame after it reads the one of the frame before.
    discard Swag.Shader.atomicAdd(ref output[push.scratch + 1], 1)
    let center = nodes[TreeHeader + tested * 2].xyz
    let extent = nodes[TreeHeader + tested * 2 + 1].xyz
    var isKept = push.classify(planes, center, extent) != .Outside
    if push.phase == .First or push.phase == .Second
    {
        // The words of the nodes keep their place while a few slots come and go.
        let visibility = push.visibility.items()
        let word       = ((push.slotCount + 1023) & ~1023_u32) + tested
        let generation = words[2] * 2
        wasHidden = wasHidden or visibility[word] == generation
        if push.phase == .Second
        {
            isKept = isKept and not push.isHidden(center, extent)
            visibility[word] = generation + (isKept ? 1 : 0)
        }
    }

    if not isKept
    {
        return
    }

    let below = level - 1
    let place = Swag.Shader.atomicAdd(ref output[levels + below * 4], 1)
    let list  = lists + words[4 + below] * share + place * 2
    output[list]     = tested | (wasHidden ? HiddenBit : 0)
    output[list + 1] = view
}

struct CompactInstanceDemand
{
    source:     ConstElements!{u32}
    target:     Elements!{u32}
    first:      u32
    primitives: u32
}

// Writes the measured IDs and their accumulated demand to mapped readback memory.
#[Swag.Shader.Compute(64)]
func compactInstanceDemand(push: CompactInstanceDemand)
{
    let invocation = Swag.Shader.globalInvocationId()
    let target     = push.target.items()
    if not push.primitives
    {
        if invocation.x == 0
        {
            target[0] = 0
        }

        return
    }

    let primitive = invocation.x + invocation.y * GroupRow * 64
    if primitive >= push.primitives
    {
        return
    }

    let source = push.source.items()
    let first  = push.first + primitive * DemandWords
    let scale  = source[first]
    if scale
    {
        let record = 1 + Swag.Shader.atomicAdd(ref target[0], 1) * CompactDemandWords
        target[record]     = primitive
        target[record + 1] = scale
        target[record + 2] = source[first + 1]
        target[record + 3] = source[first + 2]
    }
}
