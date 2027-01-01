#global #[Swag.StrictSafety]
#global public

using Core, Core.Math

// A material projected inside an affine box in world space.
//
// The box spans [-1, 1] on each axis. Local X is depth, Z and Y map to U and V.
// The material's base alpha blends its color, roughness, metallic and optional normal map.
// By default the slope of the normal map adds to the relief of the surface, as of a mark on it.
// With `coversRelief`, the map lies in the plane of the projector instead and the blend replaces the
// relief under it, as a puddle does.
struct Decal
{
    public
    {
        boxToWorld:   Matrix4x4     // Invertible transform of the projection volume.
        material:     u32           // Index in [[Prism.Scene.materials]].
        facing:       f32           // Cosine for full coverage facing against local X, fading to zero at grazing angles. Zero selects two-sided depth fading.
        coversRelief: bool          // Replaces the normal of the surface by the one of the map, which faces against local X. Ignored without a map.
    }
}

// A local override for automatic exposure. Inside the box the settings apply fully.
// Outside, their weight falls linearly with distance to the nearest point of the box.
struct MeteringVolume
{
    public
    {
        bounds:   Bounds           // Axis-aligned region in world space.
        blend:    f32              // Width of the transition in scene units. Zero gives a hard boundary.
        metering: AutoExposure     // EV limits, compensation, color gain and saturation. The view controls enablement and adaptation.
    }
}

impl MeteringVolume
{
    // Returns the share of the settings that applies to an eye at `position`, from 0 to 1.
    mtd const weightAt(position: Vector3)->f32
    {
        let lo       = .bounds.min
        let hi       = .bounds.max
        let closest  = Vector3{Math.clamp(position.x, lo.x, hi.x), Math.clamp(position.y, lo.y, hi.y), Math.clamp(position.z, lo.z, hi.z)}
        let distance = (position - closest).length()
        if distance > .blend
        {
            return 0
        }

        return .blend > 0 ? 1 - distance / .blend : 1
    }
}

// A directional coefficient texture read at the same atlas coordinates as a lightmap.
//
// Multiply the linear RGBA texel by `scale`, then add `offset`. RGB then gives the coefficients
// of the world-space shading normal and alpha gives the constant term. Their sum, floored at
// zero, multiplies the atlas irradiance. The constant term can preserve a neutral response when
// the normal turns away from the principal direction.
struct BakedIrradianceDirection
{
    public
    {
        texture: u32 = NoTexture         // Coefficient texture in [[Prism.Scene.textures]], or `NoTexture` for uniform irradiance.
        scale:   Vector4 = {2, 2, 2, 1}     // Componentwise scale of the linear samples.
        offset:  Vector4 = {-1, -1, -1, 0}  // Componentwise offset after scaling.
    }
}

// A lightmap supplies cosine-weighted indirect irradiance to a mesh placement.
//
// RGB is stored as sRGB and decoded before multiplication by `strength`. For a Lambertian
// white surface the renderer divides the result by pi. Black texels therefore represent
// complete absence of indirect diffuse light, while direct lights still shade the surface.
struct BakedIrradiance
{
    public
    {
        map:       TextureRef                   // Atlas texture, mesh UV set (0 through 3), and atlas scale, rotation and offset.
        strength:  f32 = 1                      // Non-negative multiplier of the decoded irradiance.
        direction: BakedIrradianceDirection     // Optional directional response of the same atlas region.
        shadowMap: u32 = NoBakedShadowMap       // Index in [[Prism.Scene.bakedShadowMaps]] for the same mesh UV set.
    }
}

// A binding without a precomputed shadow map.
const NoBakedShadowMap = Swag.U32.Max

// Linear signed-distance shadow channels for up to four baked lights on a surface.
//
// The same mesh UV set as the lightmap is transformed into this atlas. Each channel places
// the penumbra about 0.5, where the atlas crosses the shadow boundary. Prism multiplies
// dynamic shadowing by the decoded visibility of the corresponding light.
struct BakedShadowMap
{
    public texture:         u32     = NoTexture            // Index in [[Prism.Scene.textures]] of the shared linear RGBA atlas.
    public transform:       TextureTransform               // From the receiver's lightmap UVs to the shadow atlas.
    public lightKeys:       [4] u32     // A [[Prism.Light.bakedShadowKey]] for each RGBA channel, zero for unused.
    public inversePenumbra: Vector4 = {20, 20, 20, 20}     // Inverse width of the visibility transition, by channel.
}

// A complete 3D scene: a node hierarchy, the meshes, lights and cameras it places, the
// materials of the meshes and the textures they read.
//
// The scene owns all its data and holds no GPU resource; a [[Prism.Renderer]] uploads what it
// draws. Indices between arrays are validated by importers, so a renderer can trust them. A
// material reads a [[Prism.Texture]], which pairs an image with a [[Prism.Sampler]], so one image
// can be read through several samplers and uploaded once.
//
// An importer asked for [[Prism.ImportOptions.textureCompression]] keeps, beside the decoded image
// of a universal texture, its blocks in that format, and the blocks of a texture stored as BC, ASTC
// or ETC2 blocks; a [[Prism.Renderer]] uploads them where the device samples them, and the decoded
// image elsewhere.
struct Scene
{
    public
    {
        nodes:              Array!{Node}                  // Every node, referenced by index.
        roots:              Array!{u32}                   // Nodes without a parent, drawn in this order.
        meshes:             Array!{Mesh}                  // Geometry placed by nodes.
        materials:          Array!{Material}              // Surfaces used by primitives.
        materialShaders:    Array!{MaterialShader}        // Swag sources referenced by the scene materials.
        bakedIrradiance:    Array!{BakedIrradiance}       // Atlas bindings referenced by [[Prism.Node.bakedIrradiance]].
        bakedShadowMaps:    Array!{BakedShadowMap}        // Optional shadow bindings referenced by [[Prism.BakedIrradiance.shadowMap]].
        bakedLightVolume:   BakedLightVolume              // Optional indirect irradiance for receivers without an atlas lightmap.
        reflectionCubes:    Array!{ReflectionCube}        // Authored specular cubemaps shared by the scene's reflection captures.
        reflectionCaptures: Array!{ReflectionCapture}     // World-space placements of the authored cubemaps.
        textures:           Array!{Texture}               // Images read through samplers, referenced by materials.
        samplers:           Array!{Sampler}               // Filtering and wrapping modes of textures.
        images:             Array!{Pixel.Image}           // Decoded texture images; one that could not be read is empty.
        compressedImages:   Array!{CompressedImage}       // Authored GPU blocks or mip tails, indexed like `images` when present.
        imageFiles:         Array!{ImageFile}             // Where each image the importer left undecoded is stored, indexed like `images`; empty otherwise.
        lights:             Array!{Light}                 // Lights placed by nodes.
        metering:           AutoExposure                  // When enabled, supplies EV limits, compensation, color gain and saturation to views using automatic exposure.
        meteringVolumes:    Array!{MeteringVolume}        // Local overrides in increasing priority order, applied after scene metering.
        fog:                VolumetricFogSettings         // Height fog used by a view without its own density. The view selects quality and enablement.
        decals:             Array!{Decal}                 // World-space projections in paint order, last on top.
        waterSurfaces:      Array!{WaterSurface}          // Placed water drawn by a [[Prism.View]]. Leave `simulation` empty for scene-owned surfaces.
        cameras:            Array!{Camera}                // Cameras placed by nodes.
        openingCamera:      u32 = NoCamera                // Camera to open the scene on, [[Prism.NoCamera]] for the first visible one.
        drawAtmosphere:     bool                          // Use atmospheric directional lights to shade the visible sky.
        rayVisibility:      RayVisibility                 // Authored limits for secondary rays in a static single-camera [[Prism.View]].
        environmentIntensity: f32 = 1                    // Authored multiplier of the environment light, linear and nonnegative.
        environment:        Pixel.Image                   // Radiance around the scene, in nits, laid out as [[Prism.View.setEnvironment]] reads it; empty when the source gives none.
        skins:              Array!{Skin}                  // Joint hierarchies that deform skinned meshes.
        animations:         Array!{Animation}             // Clips that animate nodes, morph weights, visibility, materials, lights, cameras and the environment.
        variants:           Array!{String}                // Names of the material variants primitives can switch to.
        ignoredExtensions:  Array!{String}                // Extensions, features and files of the source that the scene lacks.

        // Curves and surfaces the source file holds and the importer left out, since a scene draws
        // triangles, points and segments only: the free-form curves and surfaces of an OBJ file, and
        // the NURBS curves of an FBX file. Each counts once, however often its mesh is placed.
        skippedPrimitives: u64
    }
}

impl Scene
{
    // Lists `feature` once in `ignoredExtensions`.
    internal mtd noteIgnored(feature: string)
        where ends .ignoredExtensions
    {
        for known in .ignoredExtensions where deref known == feature
        {
            return
        }

        .ignoredExtensions.add(feature)
    }

    // Returns the vertices of every primitive, however often a node places its mesh.
    internal mtd const vertexCount()->u64
    {
        var result: u64
        for ref mesh in .meshes
        {
            for ref primitive in mesh.primitives
            {
                result += primitive.positions.count
            }
        }

        return result
    }

    // Returns the transform of every node to world space, indexed like `nodes`.
    //
    // A node that no root reaches keeps the identity.
    mtd const worldTransforms()->Array!{Matrix4x4}
    {
        var result: #returntype
        result.resize(.nodes.count)
        for ref transform in result
        {
            transform.setIdentity()
        }

        func visit(scene: *const Scene, transforms: *Array!{Matrix4x4}, index: u32, parent: Matrix4x4)
        {
            let node  = ref scene.nodes[index]
            let world = node.localTransform().multiplied(parent)
            transforms[index] = world
            for child in node.children
            {
                visit(scene, transforms, child, world)
            }
        }

        for root in .roots
        {
            visit(me, ref result, root, Matrix4x4.createIdentity())
        }

        return result
    }

    // Reports, for every node, whether a root reaches it through visible nodes only. Only those
    // nodes are drawn.
    internal mtd const reachedNodes()->Array!{bool}
    {
        var result: #returntype
        result.resize(.nodes.count)
        var pending: Array!{u32}
        pending.add(.roots.toSlice())
        while not pending.isEmpty()
        {
            let index = pending.popBack()
            if not .nodes[index].visible
            {
                continue
            }

            result[index] = true
            pending.add(.nodes[index].children.toSlice())
        }

        return result
    }

    // Returns the morph target weights that node `node` gives its mesh: its own, else the
    // defaults of the mesh. Empty when both are, which weighs every target zero.
    mtd const morphWeights(node: u32)->[..] const f32
    {
        let placed = ref .nodes[node]
        if not placed.weights.isEmpty() or placed.mesh == NoMesh
        {
            return placed.weights.toSlice()
        }

        return .meshes[placed.mesh].weights.toSlice()
    }

    // Returns the index in `images` of the image that `reference` reads, or `NoImage`.
    mtd const imageOf(reference: TextureRef)->u32
    {
        if reference.texture >= .textures.count
        {
            return NoImage
        }

        return .textures[reference.texture].image
    }

    // Returns the sampler that `reference` reads with, the defaults when it names none.
    mtd const samplerOf(reference: TextureRef)->Sampler
    {
        if reference.texture >= .textures.count
        {
            return {}
        }

        let sampler = .textures[reference.texture].sampler
        return sampler < .samplers.count ? .samplers[sampler] : Sampler{}
    }

    // Returns the world-space box of the placed meshes and bounded water surfaces.
    mtd const bounds()->Bounds => .placedBounds([])

    // Upload already visits every vertex. Reuse its mesh boxes for the initial probe layout.
    internal mtd const placedBounds(boxes: [..] const Bounds)->Bounds
    {
        var result: #returntype
        let transforms = .worldTransforms()
        let reached    = .reachedNodes()

        // Separate actors often share a dense source mesh. Measure it once per
        // query, keeping unreachable geometry out of the scan.
        var measured: Array!{Bounds}
        if not boxes.count
        {
            measured.resize(.meshes.count)
        }

        // A map can place millions of instances, and one node most of them: the work is cut by placement.
        struct PlacedRun
        {
            node:   u64
            first:  u64
            count:  u64
            bounds: Bounds
        }

        const RunPlacements = 4096_u64
        var placed: Array!{PlacedRun}
        for node, index in .nodes where node.mesh != NoMesh and reached[index]
        {
            if not boxes.count and measured[node.mesh].isEmpty()
            {
                measured[node.mesh] = .meshes[node.mesh].bounds()
            }

            let count = node.placementCount()
            for run in (count + RunPlacements - 1) / RunPlacements
            {
                let first = run * RunPlacements
                placed.add({node: index, first: first, count: Math.min(count - first, RunPlacements)})
            }
        }

        let runs   = placed.toSlice()
        let nodes  = .nodes.toSlice()
        let worlds = transforms.toSlice()
        let locals = boxes.count ? boxes : measured.toSlice()
        parallel for |runs, nodes, worlds, locals| index in runs.count
        {
            let run   = ref runs[index]
            let node  = ref nodes[run.node]
            let world = worlds[run.node]
            let local = locals[node.mesh]
            if node.instances.isEmpty()
            {
                run.bounds = local.transformed(world)
                continue
            }

            for instance in node.instances.toSlice()[run.first until run.first + run.count]
            {
                run.bounds.add(local.transformed(instance.toMatrix4x4().multiplied(world)))
            }
        }

        for ref run in placed
        {
            result.add(run.bounds)
        }

        for ref water in .waterSurfaces where water.geometry == .Bounded
        {
            result.add(Vector3{water.center.x - water.halfSize.x, water.elevation, water.center.y - water.halfSize.y})
            result.add(Vector3{water.center.x + water.halfSize.x, water.elevation, water.center.y + water.halfSize.y})
        }

        return result
    }

    // Returns a scene that holds only the mesh that node `node` places, where this scene places it.
    //
    // The result owns copies of the geometry, the materials, their textures and the skin of that
    // mesh, the instances of the node, and the nodes that place them: the ancestors of `node`, and
    // the joints of the skin. A clip keeps the channels that move these nodes or change these
    // materials, and one left without channels is dropped. The children of `node`, the other meshes,
    // the lights, the cameras and the environment stay out.
    //
    // The mesh is always shown: neither a hidden node nor an animated visibility is kept. `node`
    // must place a mesh, and the scene must be valid, as an importer returns it.
    //
    // ```swag
    // let scene = try Prism.Scene.load("kitchen.glb")
    // for node, index in scene.nodes where node.mesh != Prism.NoMesh
    // {
    //     let bytes = try Prism.Usd.encode(scene.isolatedObject(cast(u32, index)), .Package)
    // }
    // ```
    mtd const isolatedObject(node: u32)->Scene
    {
        Swag.assert(node < .nodes.count and .nodes[node].mesh != NoMesh, "the node must place a mesh")
        return ObjectIsolation.run(me, node)
    }

    // Returns the number of triangles drawn, counting a mesh once per placement: per node that
    // places it, and per instance of such a node. Primitives whose geometry stays in its files
    // ([[Prism.Primitive.deferred]]) count the triangles their files hold.
    mtd const triangleCount()->u64
    {
        var result: u64
        let reached = .reachedNodes()
        for node, index in .nodes where node.mesh != NoMesh and reached[index]
        {
            for primitive in .meshes[node.mesh].primitives
            {
                result += (primitive.triangleCount() + primitive.deferred.indexCount / 3) * node.placementCount()
            }
        }

        return result
    }
}
