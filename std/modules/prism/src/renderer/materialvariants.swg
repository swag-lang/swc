#global public

using Core

impl Renderer
{
    // Draws the uploaded `scene` with the materials of variant `variant`, an index in
    // [[Prism.Scene.variants]], or with its own materials for `NoVariant`.
    //
    // `scene` is the one uploaded: only the primitives that name another material under the variant
    // change, and nothing is copied again. The next frames may wait for the shaders of materials
    // drawn for the first time. The variant belongs to the uploaded scene: every world this
    // renderer draws shows it, until another call or another upload, which goes back to `NoVariant`.
    //
    // Fails with `BadParameterError` for a variant the scene does not have.
    mtd setVariant(scene: *const Scene, variant: u32) fail
        where ends .cullMeshes
        where ends .cullPrimitives
    {
        if variant == .variant
        {
            return
        }

        .finishFrames()
        try .applyVariant(scene, variant)
    }

    // Returns the material variant the frames show, or `NoVariant`.
    mtd const shownVariant()->u32 => .variant
}

internal impl Renderer
{
    // Does what [[Prism.Renderer.setVariant]] does once no frame reads the primitives.
    mtd applyVariant(scene: *const Scene, variant: u32) fail
        where ends .cullMeshes
        where ends .cullPrimitives
    {
        if variant != NoVariant and variant >= scene.variants.count
        {
            fail Errors.BadParameterError{"the scene has no such material variant"}
        }

        .variant = variant
        .marks.applyVariant(scene, variant, .defaultMaterial)
        var changed = false
        var index   = 0_u32
        for mesh in scene.meshes
        {
            for ref primitive in mesh.primitives
            {
                let current = index
                index += 1
                if not primitive.variants.isEmpty()
                {
                    let named    = primitive.materialFor(variant)
                    let material = named < scene.materials.count ? named : .defaultMaterial
                    if .primitives[current].material != material
                    {
                        changed = true
                        .setPrimitiveMaterial(current, material)
                        if .rayScene.uploaded
                        {
                            .rayScene.setPrimitiveMaterial(me, scene, current, primitive, material)
                        }
                    }
                }
            }
        }

        if not changed
        {
            return
        }

        // Shadows drawn from the other surfaces go, in every view.
        .refreshCullEligibility()
        .dropRetainedShadows = true
        for slot in .views where slot.state
        {
            slot.state.shadows.retainedViews = 0
        }

        try .prepareMaterialPipelines(scene)
    }

    // Builds the pipelines of the resident primitives that name a material under some variant.
    private mtd prepareMaterialPipelines(scene: *const Scene) fail
    {
        var index = 0_u32
        for mesh in scene.meshes
        {
            for ref primitive in mesh.primitives
            {
                if not primitive.variants.isEmpty() and .primitives[index].indexCount
                {
                    try .prepareMaterialPipeline(index)
                }

                index += 1
            }
        }
    }

    // Builds the pipelines the camera passes need first to draw resident primitive `index`.
    mtd prepareMaterialPipeline(index: u32) fail
    {
        let gpu      = ref .primitives[index]
        let deformed = .deformation.deforms(index)
        if .materials[gpu.material].transparent
        {
            discard try .pipelineFor(gpu, .Transparent, false, deformed)
        }
        else
        {
            discard try .pipelineFor(gpu, .Depth, false, deformed)
            // The resolve of the visibility buffer shades it in place of the forward pass ([[cameraPipelines]]).
            // Its variant depends on the lights and the passes of the view, which the first frame decides.
            let isResolved = .supportsVisibilityBuffer() and not deformed
            discard try .pipelineFor(gpu, .Opaque, false, deformed, baseOnly: isResolved)
            if isResolved and .visibilityWanted
            {
                discard try .pipelineFor(gpu, .VisibilityResolve, false, false)
            }
        }
    }

    // Draws primitive `index` with material `material` of the table from now on.
    private mtd setPrimitiveMaterial(index, material: u32)
    {
        const StreamBits = ShaderKey.PrimitiveMask | ShaderKey.FlatNormalBit | ShaderKey.LevelFadeBit
        let gpu = ref .primitives[index]
        gpu.material  = material
        gpu.key       = .materials[material].key | (gpu.key & StreamBits)
        gpu.pipelines = Unresolved

        // A surface with holes hides nothing.
        if .materials[material].transparent or (ShaderKey{gpu.key}).alphaMode() != .Opaque
        {
            gpu.occluder = {}
        }
    }
}

internal impl RayScene
{
    // Notes that primitive `index` can name the materials of `primitive.variants`: its acceleration
    // structure and the probe shader keep what the most demanding one needs.
    mtd addVariants(index: u32, primitive: *const Primitive)
    {
        for mapping in primitive.variants where mapping.material < .materials.count
        {
            .noteProbeSurface(mapping.material)
            if .testsHits(mapping.material)
            {
                discard .variantCandidates.add(index)
            }
        }
    }

    // Reports whether a hit on primitive `index` can need a test, under any material variant.
    mtd const primitiveTestsHits(index: u32)->bool
    {
        return .testsHits(.primitives[index].material) or .variantCandidates.contains(index)
    }

    // Traces primitive `index` of `scene` with entry `material` of the table of `renderer`.
    mtd setPrimitiveMaterial(renderer: *const Renderer, scene: *const Scene, index: u32, primitive: *const Primitive, material: u32)
    {
        .keepFocusPrimitive(index)
        let record = ref .primitives[index]
        record.material = material

        // Streamed proxies emit the radiance of their material evenly.
        if .spans[index].streamed
        {
            .emission[index].clear()
            if .emits[material]
            {
                .emission[index].resize(record.triangleCount)
                .emission[index].fill({1, 1, 1})
            }
        }
        else
        {
            .emission[index] = .sceneEmission(renderer, scene, primitive, material)
        }

        .hasVariant        = true
        .primitivesChanged = true
        .preparedPlacement = 0
        .instanceRevision  += 1
    }
}
