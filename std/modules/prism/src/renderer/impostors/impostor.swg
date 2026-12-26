#global public

using Core, Core.Math

// Offline capture settings for a static mesh impostor.
struct ImpostorSettings
{
    public
    {
        resolution: u32 = 128       // Square image size in texels, from 32 to 512.
        azimuths:   u32 = 8         // Views per elevation ring, from 4 to 16.
        elevations: u32 = 5         // Elevation rings including the horizon, 3, 5 or 7. Two polar views are added.
        sunHour:    f32 = 10.25     // Local solar time for the clear-sky capture, from 6 to 18.
        environmentIntensity: f32 = 0.65     // Linear intensity of the ambient sky, finite and nonnegative.
        atlas:      bool            // Shares one padded texture across the views of this mesh.
        relight:    bool            // Bakes depth and normals for runtime light, with mip-streamed atlases.
    }
}

// One mesh's directional billboards. Each view is a mesh index in a streamable world catalog.
#[Swag.Opaque]
struct Impostor
{
    layout: ImpostorLayout
    pack:   WorldPack
}

internal struct ImpostorLayout
{
    version:    u32 = 1
    azimuths:   u32
    elevations: u32
    center:     Vector3
}

impl ImpostorLayout
{
    mtd const count()->u32 => .azimuths * .elevations + 2

    mtd const isValid()->bool
    {
        return .azimuths >= 4 and
               .azimuths <= 16 and
               .elevations >= 3 and
               .elevations <= 7 and
               .elevations % 2 == 1
    }

    private mtd const elevationStep()->f32 => 180 / cast(f32, .elevations + 1)

    mtd const camera(view: u32)->OrbitCamera
    {
        let firstPole = .azimuths * .elevations
        if view >= firstPole
        {
            let pitch = view == firstPole ? -OrbitCamera.MaxPitch : OrbitCamera.MaxPitch
            return {target: .center, pitch: Angle.fromDegrees(pitch)}
        }

        let yaw   = cast(f32, view % .azimuths) * 360 / cast(f32, .azimuths)
        let pitch = (cast(f32, view / .azimuths) - cast(f32, .elevations / 2)) * .elevationStep()
        return {target: .center, yaw: Angle.fromDegrees(yaw), pitch: Angle.fromDegrees(pitch)}
    }

    mtd const select(direction: Vector3)->u32
    {
        let middle = .elevations / 2
        if not direction.isFinite() or direction.isZero()
        {
            return .azimuths * middle
        }

        // For each ring the closest azimuth is the same. Project to its meridian to select
        // the nearest ring, then compare that direction with the pole on the same hemisphere.
        let step    = Math.atan2(direction.x, direction.z) * cast(f32, .azimuths) / (2 * ConstF32.Pi)
        let azimuth = cast(u32, cast(s32, Math.floor(step + 0.5)) + cast(s32, .azimuths)) % .azimuths
        let yaw     = Angle.fromDegrees(cast(f32, azimuth) * 360 / cast(f32, .azimuths))
        let along   = direction.x * yaw.sin() + direction.z * yaw.cos()
        let pitch   = Math.toDegrees(Math.atan2(direction.y, along)) / .elevationStep()
        let ring    = cast(u32, Math.clamp(Math.floor(pitch + 0.5) + cast(f32, middle), 0, cast(f32, .elevations - 1)))
        let view    = azimuth + ring * .azimuths
        let pole    = .azimuths * .elevations + (direction.y >= 0 ? 1_u32 : 0_u32)
        return direction.dot(.camera(pole).axes().back) > direction.dot(.camera(view).axes().back) ? pole : view
    }
}

impl Impostor
{
    // Bakes one mesh in local space and writes a world pack to path. Geometry, materials and
    // textures used by the mesh must already be loaded. Supports opaque and masked triangles.
    //
    // The default pack stores lit color from a fixed sun and sky. With `relight`, the pack
    // stores albedo, shading normals, and a depth mesh. Lighting, shadows and the mesh wind
    // response are evaluated at runtime. This mode requires [[Prism.ITargetTexelReadback]].
    // Both modes capture the source at rest.
    // Run on a thread that owns the device, outside an active frame.
    // Fails for unsupported geometry or materials, invalid settings, or rendering and write errors.
    func bake(device: IDevice, source: *const Scene, mesh: u32, path: string, settings: ImpostorSettings = {}) fail
    {
        var layout = ImpostorLayout{azimuths: settings.azimuths, elevations: settings.elevations}
        if mesh >= source.meshes.count or
           not layout.isValid() or
           settings.resolution < 32 or
           settings.resolution > 512 or
           not (settings.sunHour >= 6 and settings.sunHour <= 18) or
           not Math.isFinite(settings.environmentIntensity) or
           settings.environmentIntensity < 0
        {
            fail Errors.BadParameterError{"invalid impostor mesh or capture settings"}
        }

        if settings.relight and not (device is ITargetTexelReadback)
        {
            fail Errors.BadParameterError{"relightable impostors need target texel readback"}
        }

        let geometry = ref source.meshes[mesh]
        let bounds   = geometry.bounds()
        let radius   = bounds.radius()
        if radius <= 0 or
           not Math.isFinite(radius * 5) or
           not bounds.center().isFinite() or
           geometry.primitives.isEmpty() or
           not geometry.marks.isEmpty()
        {
            fail Errors.BadParameterError{"an impostor needs a mesh with finite triangle bounds"}
        }

        for ref primitive in geometry.primitives
        {
            if not primitive.deferred.isEmpty() or
               primitive.indices.isEmpty() or
               not primitive.influences.isEmpty() or
               not primitive.targets.isEmpty()
            {
                fail Errors.UnsupportedFormatError{"an impostor needs resident static triangles"}
            }

            if primitive.material < source.materials.count
            {
                let material = ref source.materials[primitive.material]
                if material.alphaMode == .Blend or material.transmission > 0
                {
                    fail Errors.UnsupportedFormatError{"an impostor cannot capture blended or refractive surfaces"}
                }

                for reference in material.textures
                {
                    let image = source.imageOf(reference)
                    if image < source.imageFiles.count and not source.imageFiles[image].path.isEmpty()
                    {
                        fail Errors.UnsupportedFormatError{"an impostor needs resident source textures"}
                    }
                }
            }
        }

        let scene = ObjectIsolation.meshScene(source, mesh)
        var world: RenderWorld
        world.extract(ref scene)

        var renderer = try Renderer.create(device, {quality: .Reference, mode: .Thumbnail, pacing: .Fixed})
        renderer.settings.samples              = 1
        renderer.settings.headlight            = 0
        renderer.settings.toneMapper           = .Clamp
        renderer.settings.solarSky             = {hour: settings.sunHour, atmosphere: .Clear}
        renderer.settings.environmentIntensity = settings.environmentIntensity
        renderer.settings.shadows.enabled      = true
        try renderer.upload(ref scene)
        layout.center = bounds.center()
        if settings.relight
        {
            layout.version = 2
            try bakeRelitImpostor(ref renderer, ref world, path, layout, bounds, settings.resolution, geometry.wind)
            return
        }

        let target = try device.createTarget({width: settings.resolution, height: settings.resolution})
        defer device.destroyTarget(target)
        var writer: ImpostorWriter
        writer.begin()
        var atlas: ImpostorAtlas
        if settings.atlas
        {
            atlas = .create(settings.resolution, layout.count())
        }

        for view in layout.count()
        {
            var camera = layout.camera(cast(u32, view))
            camera.sceneRadius = radius
            camera.distance    = radius * 3
            camera.halfHeight  = radius * (1 + 4 / cast(f32, settings.resolution))
            try renderer.render(ref world, camera, target, Vector4.Zero)
            var image = try device.readTarget(target)
            let quad  = cropImpostor(ref image, camera)
            padImpostorColor(ref image)
            if settings.atlas
            {
                let uv = atlas.place(cast(u32, view), ref image)
                writer.add(quad, Swag.makeSlice(cast([*] const u8, uv), #sizeof(uv)), true)
            }
            else
            {
                let png = try image.encodeToBytes("view.png")
                writer.add(quad, png.toSlice())
            }
        }

        if settings.atlas
        {
            let texture = atlas.encode()
            try writer.save(path, layout, texture.toSlice())
        }
        else
        {
            try writer.save(path, layout)
        }
    }

    // Reads the directional layout and world catalog. Image and geometry payloads stay on disk.
    // Keep the pack file accessible and unchanged while a renderer uses it.
    func open(path: string)->Impostor fail
    {
        var pack       = try WorldPack.open(path)
        let resource   = pack.index.find(WorldPack.Resource)
        let descriptor = pack.index.descriptor(resource)
        var layout: ImpostorLayout
        if descriptor.count != #sizeof(ImpostorLayout)
        {
            fail Errors.InvalidFormatError{"world pack has no impostor layout"}
        }

        Memory.copy(ref layout, descriptor.buffer, descriptor.count)
        if (layout.version != 1 and layout.version != 2) or
           not layout.isValid() or
           not layout.center.isFinite() or
           layout.count() != pack.scene.meshes.count or
           (layout.version == 2 and pack.scene.images.count != 2)
        {
            fail Errors.InvalidFormatError{"invalid impostor layout"}
        }

        return {layout, #move pack}
    }

    // Mounts the view catalog in the stream. Add a view's firstMesh + view to a cell placement
    // and prefetch it normally to load only the geometry and texture it uses.
    mtd const mount(stream: *WorldStreaming)->WorldPackMount fail => try stream.mountPack(ref .pack)

    // Returns the number of views in the pack. Stable across all instances of the mesh.
    mtd const viewCount()->u32 => .layout.count()

    // Selects a view index from the direction toward the eye in mesh space.
    // For perspective views pass the mesh-local eye minus [[Prism.Impostor.center]].
    // For orthographic views transform the camera's backward direction as a vector.
    // A zero or nonfinite direction selects the front view on the horizon.
    mtd const select(direction: Vector3)->u32 => .layout.select(direction)

    // Selects a view from a perspective eye and the inverse of the instance placement.
    //
    // Express the eye and the placement in the same coordinate system, including after a
    // world rebase. Reuse the inverse affine transform when selecting again for that instance.
    mtd const selectEye(eye: Vector3, worldToMesh: Matrix4x4)->u32
        => .select(worldToMesh.transformPoint(eye) - .layout.center)

    // Returns the mesh-local pivot for the capture cameras. The placed mesh keeps its original origin.
    mtd const center()->Vector3 => .layout.center
}
