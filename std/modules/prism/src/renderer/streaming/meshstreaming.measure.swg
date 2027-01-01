#global public

using Core, Core.Math, Swag

internal impl Renderer
{
    // Measures, for each streamed primitive a draw of the frame shows, the screen pixels one of
    // its local units covers at the nearest point of its box, and the share of the screen its
    // boxes cover across the outputs in the view batch.
    //
    // The draws whose clusters the GPU's cut of `cut` asks for are measured there instead
    // ([[GpuClusterCut]]).
    //
    // `measures` holds what [[measureDraws]] found for each of the `items`.
    mtd measureMeshDemand(world: *const RenderWorld, items: [..] const DrawItem, measures: [..] const DrawMeasure, viewProjection: Matrix4x4, eye: Vector3, pixels, weight: f32, cut: maybe *GpuCulling = null)
    {
        let streaming = .meshStreaming
        if not streaming
        {
            return
        }

        let planner = .instanceDemand.meshes ? streaming.planner : null
        // Charge refinement to the current frame. The cursor is an offset, never
        // a retained draw: a new camera always measures the current visible set.
        let slice = StreamingFrameBudget.start(cut != null and .streamScheduler != null and not .fixedFrameSeconds, .settings.resolution.targetMs)
        var first = 0_u64
        if cut and .streamScheduler and not .fixedFrameSeconds
        {
            first = cut.nextMeasure < items.count ? cut.nextMeasure : 0
            cut.nextMeasure = 0
        }

        var measured, full = false
        // A missing root is the entire request when the coarsest level exceeds
        // the error. Remember that decision only for this view. A collision
        // merely repeats the measure, and a smaller placement still tests its frustum.
        var roots: [256] u32
        for item, number in items where item.primitive < streaming.byPrimitive.count
        {
            let index = item.primitive < streaming.byPrimitive.count ? streaming.byPrimitive[item.primitive] : MeshStreaming.NotStreamed
            if index == MeshStreaming.NotStreamed
            {
                continue
            }

            let view = measures[number]
            if not view.seen
            {
                continue
            }

            if not streaming.meshes[index].seen
            {
                streaming.touchCameraDemand(index)
            }
            let streamed = ref streaming.meshes[index]
            if planner and not streamed.seen and streaming.active.positions[index]
            {
                planner.cameraDemand.add({mesh: index})
            }

            streamed.coverage = Math.min(streamed.coverage + view.coverage * weight, 1)
            streamed.seen     = true

            // The GPU reports its page demand. A fallback reports its own
            // level, so a successful cut needs no matching classic detail.
            if cut and cut.demanding.contains(item.id())
            {
                continue
            }

            let dag = ref streamed.clusters
            if not streaming.hasClusters or dag.isEmpty()
            {
                streamed.scale = Math.max(streamed.scale, view.scale)
                continue
            }

            let needsRoot = not dag.isGroupResident(dag.root())
            let bucket = index & (roots.count - 1)
            if needsRoot and roots[bucket] == index + 1
            {
                continue
            }

            // Guarantee one cut even when the base pass alone used the slice.
            // Seen and coverage already request the base. Deferral alone is
            // no reason to request the full classic mesh as well.
            if not full and measured and not slice.hasRoom()
            {
                cut!.nextMeasure = number
                full = true
            }

            if full or number < first
            {
                continue
            }

            measured = true
            if not .measureMeshClusters(world, deref item, viewProjection, index, view.scale, eye, pixels)
            {
                streamed.scale = Math.max(streamed.scale, view.scale)
            }
            else if needsRoot
            {
                roots[bucket] = index + 1
            }
        }
    }

    // An unstreamed primitive without streamed material images has no camera demand.
    // Depth feedback is handled separately: it must still measure every candidate.
    mtd const hasDrawDemand(primitive: u32)->bool
    {
        if let meshes = .meshStreaming where primitive < meshes.byPrimitive.count and
                                           meshes.byPrimitive[primitive] != MeshStreaming.NotStreamed
        {
            return true
        }

        if let images = .imageStreaming where primitive < .primitives.count and primitive < images.texelScales.count
        {
            let material = .primitives[primitive].material
            return material + 1 < images.useFirst.count and images.useFirst[material] != images.useFirst[material + 1]
        }

        return false
    }

    // Fills `streamMeasures` with the [[screenMeasure]] of the `items`, on workers when there
    // are many. Without depth feedback, draws with no streaming demand need no measure.
    mtd measureDraws(world: *const RenderWorld, items: [..] const DrawItem, viewProjection: Matrix4x4, eye: Vector3, pixels, screenArea: f32, feedback: maybe *const StreamingOcclusion)
        where ends .streamMeasures
    {
        const Batch = 4096_u64
        .streamMeasures.resize(items.count)
        let renderer = me
        let output   = .streamMeasures.toSlice()
        let depth    = cameraLodDepth(viewProjection)
        func measure(renderer: *const Renderer, world: *const RenderWorld, items: [..] const DrawItem, output: [..] DrawMeasure, eye: Vector3, depth: Vector4, pixels, screenArea: f32, feedback: maybe *const StreamingOcclusion)
        {
            let allMeshes = renderer.meshStreaming and renderer.meshStreaming.meshes.count >= renderer.primitives.count
            let filter = not feedback and not allMeshes and (renderer.meshStreaming != null or renderer.imageStreaming != null)
            if not filter
            {
                for item, number in items
                {
                    output[number] = renderer.screenMeasure(world, item.instance, item.primitive, eye, depth, pixels, screenArea, feedback)
                }
                return
            }

            for item, number in items
            {
                output[number] = renderer.hasDrawDemand(item.primitive) ?
                                 renderer.screenMeasure(world, item.instance, item.primitive, eye, depth, pixels, screenArea, feedback) : DrawMeasure{}
            }
        }

        if items.count <= Batch
        {
            measure(renderer, world, items, output, eye, depth, pixels, screenArea, feedback)
            return
        }

        var view = DrawMeasureView{renderer, world, items, output, eye, depth, pixels, screenArea, feedback}
        parallel for |ref view| batch in (items.count + Batch - 1) / Batch
        {
            let first = batch * Batch
            let last  = Math.min(first + Batch, view.items.count)
            measure(view.renderer, view.world, view.items[first until last], view.output[first until last], view.eye, view.depth, view.pixels, view.screenArea, view.feedback)
        }
    }

    // Returns, for primitive `primitive` drawn by instance `instance`, the screen pixels one
    // local unit covers at the nearest point of its box and the share of the screen its box
    // covers, for a view where a unit at a distance of one covers `pixels`; not seen when it has
    // no box.
    mtd const screenMeasure(world: *const RenderWorld, instance, primitive: u32, eye: Vector3, depth: Vector4, pixels, screenArea: f32, feedback: maybe *const StreamingOcclusion = null)->DrawMeasure
    {
        var result: #returntype
        let transform = world.transforms[instance]
        var box       = world.boxes[instance]
        if not world.isDeformed(instance)
        {
            box = world.windBox(world.primitiveBoxes[primitive], instance).transformed(transform)
        }

        if box.isEmpty()
        {
            return result
        }

        if feedback and feedback.occludes(box)
        {
            return {hidden: true}
        }

        let radius   = box.extent.length()
        let distance = (box.center - eye).length()
        let nearest  = Math.max(lodDistance(box.center - eye, box.extent, depth), 0.0001)
        let span     = pixels * radius / Math.max(distance, radius)
        result.scale    = pixels * largestScale(transform) / nearest
        result.coverage = Math.min(Math.ConstF32.Pi * span * span / screenArea, 1)
        result.seen     = true
        return result
    }

    // Returns the entries of `meshLevels` that the camera's draw of primitive `primitive` by
    // instance `instance` shows, `NoLevel` for a primitive without levels: the level its
    // crossfade state holds ([[LevelFades]]), and the one it fades toward. Records the finest one
    // for the plan of the next frame.
    mtd cameraLevels(world: *const RenderWorld, instance, primitive: u32, advance = true)->LevelChoice
    {
        let gpu = ref .primitives[primitive]
        if not gpu.levelCount
        {
            return {level: NoLevel}
        }

        // Before the first measure, the finest resident level.
        let levels     = .meshLevels.toSlice()[gpu.levelFirst until gpu.levelFirst + gpu.levelCount]
        let scale      = .lodPixels > 0 ? .screenMeasure(world, instance, primitive, .lodEye, .lodDepth, .lodPixels, 1).scale : Swag.F32.Inf
        let key        = (cast(u64, instance) << 32) | primitive
        let generation = world.generations[instance]
        var result: LevelChoice
        if advance
        {
            result = .levelFades.advance(key, levels, gpu.levelResident, scale, .meshLevelError, generation)
            .noteDrawnLevel(primitive, result.next != NoLevel ? Math.min(result.level, result.next) : result.level)
        }
        else if let found = .levelFades.transitions.tryFind(key) where found.value.generation == generation and
                                                                       found.value.shown >= gpu.levelResident and
                                                                       found.value.target >= gpu.levelResident and
                                                                       found.value.shown < gpu.levelCount and
                                                                       found.value.target < gpu.levelCount
        {
            result = LevelFades.choiceOf(ref found.value)
        }
        else
        {
            result.level = coarsestWithin(levels, gpu.levelResident, scale, .meshLevelError)
        }

        let last = ref levels[gpu.levelCount - 1]
        if result.next == NoLevel and result.level + 1 == gpu.levelCount and last.distantCount and
           .meshLevelError > 0 and last.distantError * scale <= .meshLevelError
        {
            result.level += 1
        }

        result.level += gpu.levelFirst
        if result.next != NoLevel
        {
            result.next += gpu.levelFirst
        }

        return result
    }

    // Returns the entry of `meshLevels` a caster of primitive `primitive` by instance `instance`
    // draws in shadow view `view`, `NoLevel` for a primitive without levels, and how far it moves
    // away from the light: its level is chosen from the size of the view's texels at the caster,
    // with the rule of the camera and the error of [[Prism.Renderer.setMeshShadowLevelError]], and
    // switched rather than faded; the caster moves by the error of that level, in world units.
    mtd shadowLevel(world: *const RenderWorld, view: *const ShadowView, instance, primitive: u32, streams = true)->struct {level: u32, offset: f32}
    {
        var result: #returntype
        result.level = NoLevel
        let gpu = ref .primitives[primitive]
        if not gpu.levelCount
        {
            return result
        }

        let measure = .shadowMeasure(world, view, instance, primitive)
        let levels  = .meshLevels.toSlice()[gpu.levelFirst until gpu.levelFirst + gpu.levelCount]
        let level   = coarsestWithin(levels, gpu.levelResident, measure.texels, .meshShadowError)
        result.level  = gpu.levelFirst + level
        result.offset = .casterOffsets ? levels[level].error * measure.worldScale : 0

        // The levels shadows ask for stream beside the camera's, with `streams`.
        if let streaming = .meshStreaming where streams
        {
            if primitive < streaming.byPrimitive.count and streaming.byPrimitive[primitive] != MeshStreaming.NotStreamed
            {
                let streamed = ref streaming.meshes[streaming.byPrimitive[primitive]]
                streamed.noteCasterDemand(measure.texels, streaming.plans, view.paged)
            }
        }

        .noteDrawnLevel(primitive, level)
        return result
    }

    // Returns the texels of shadow view `view` one local unit of primitive `primitive` drawn by
    // instance `instance` covers at the point of its box nearest the light, and the largest
    // scale of the instance's transform. The size of a texel depends on the light and the caster,
    // and on the camera only through how near it comes to the view's receivers
    // ([[ShadowView.texelLimit]]), so the level a caster draws does not change as the camera turns.
    mtd const shadowMeasure(world: *const RenderWorld, view: *const ShadowView, instance, primitive: u32)->struct {texels: f32, worldScale: f32}
    {
        var result: #returntype
        let transform = world.transforms[instance]
        result.worldScale = largestScale(transform)
        var box = world.boxes[instance]
        if not world.isDeformed(instance)
        {
            box = world.windBox(world.primitiveBoxes[primitive], instance).transformed(transform)
        }

        if box.isEmpty()
        {
            return result
        }

        let texels = shadowTexels(view)
        let alongW = Vector3{texels.depth.x, texels.depth.y, texels.depth.z}
        let w      = Math.max(alongW.dot(box.center) + texels.depth.w - box.extent.length() * alongW.length(), 0.0001)
        result.texels = texels.pixels / w * result.worldScale
        return result
    }

    // Returns the texels of shadow view `view` a world unit covers where the clip w is one, at most
    // those the screen resolves at its receivers ([[ShadowView.texelLimit]]), and the
    // clip w of a world point `p` as `dot(p, depth.xyz) + depth.w`: one for an orthographic view.
    func shadowTexels(view: *const ShadowView)->struct {pixels: f32, depth: Vector4}
    {
        // With row vectors, clip x, y and w grow along the first, second and fourth columns.
        let m      = view.viewProjection.m
        let alongX = Vector3{m[0, 0], m[1, 0], m[2, 0]}.length()
        let alongY = Vector3{m[0, 1], m[1, 1], m[2, 1]}.length()
        let alongW = Vector3{m[0, 3], m[1, 3], m[2, 3]}
        let focal  = Math.max(alongX, alongY)

        // Perspective division adds -ndc * dw to the projected displacement.
        // The two image axes are orthogonal to depth and |ndc| <= sqrt(2)
        // inside a tile. The same bound reduces to focal for a cascade.
        var pixels = 0.5 * cast(f32, view.tile.size) * Math.sqrt(focal * focal + 2 * alongW.dot(alongW))
        if view.texelLimit > 0
        {
            pixels = Math.min(pixels, view.texelLimit)
        }

        if view.paged
        {
            pixels /= view.casterScale
        }

        return {pixels, {m[0, 3], m[1, 3], m[2, 3], m[3, 3]}}
    }

    // Records that a draw or a caster of the frame drew level `level` of primitive `primitive`.
    mtd noteDrawnLevel(primitive, level: u32)
    {
        if let streaming = .meshStreaming
        {
            if primitive < streaming.byPrimitive.count and streaming.byPrimitive[primitive] != MeshStreaming.NotStreamed
            {
                let streamed = ref streaming.meshes[streaming.byPrimitive[primitive]]
                streamed.drawn = Math.min(streamed.drawn, level)
            }
        }
    }
}
