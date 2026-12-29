#global internal

using Core, Core.Math

// Splits a fog grid into blocks of eight cells on each axis.
struct FogVolumeGrid
{
    columns, rows, slices: u32
    near, far: f32
}

impl FogVolumeGrid
{
    const Side = 8_u32

    mtd const width()->u32  => (.columns + Side - 1) / Side
    mtd const height()->u32 => (.rows + Side - 1) / Side
    mtd const length()->u64 => cast(u64, .width()) * .height() * ((.slices + Side - 1) / Side)

    private mtd const slice(depth: f32)->u32
    {
        let amount = Math.log(Math.clamp(depth, .near, .far) / .near) / Math.log(.far / .near)
        return Math.min(cast(u32, amount * .slices), .slices - 1)
    }

    mtd const mark(masks: [..] u32, camera: *const CameraFrame, sphere: Vector4, bits: u32)
    {
        let center = Vector3{sphere.x, sphere.y, sphere.z}
        let radius = sphere.w
        let depth  = -camera.view.transformPoint(center).z
        let box    = WorldBox{center, {radius, radius, radius}}
        if camera.planes.classify(box) != .Outside
        {
            .markBounds(masks, camera.viewProjection, box, depth - radius, depth + radius, bits)
        }
    }

    // Projects the bounds of either authored shape. Returns false if they cannot be bounded.
    mtd const markShape(masks: [..] u32, camera: *const CameraFrame, toLocal: Matrix4x4, bits: u32)->bool
    {
        // The shader uses the affine part of toLocal for both shapes. A transformed unit
        // box encloses a sphere as well, including under nonuniform scales and shears.
        var local = toLocal
        local.m[0, 3] = 0
        local.m[1, 3] = 0
        local.m[2, 3] = 0
        local.m[3, 3] = 1
        let determinant = local.determinant()
        if determinant == 0 or not Math.isFinite(determinant)
        {
            return false
        }

        var box = WorldBox{{}, {1, 1, 1}}.transformed(local.inverted())
        if not box.center.isFinite() or not box.extent.isFinite()
        {
            return false
        }

        // Cover the rounding between the CPU bounds and the shader's reconstructed positions.
        let scale = Math.max(Math.abs(box.center.x) + box.extent.x,
                             Math.max(Math.abs(box.center.y) + box.extent.y, Math.abs(box.center.z) + box.extent.z))
        let padding = 1e-5 * Math.max(scale, 1)
        box.extent += {padding, padding, padding}
        let view = box.transformed(camera.view)
        if not view.center.isFinite() or not view.extent.isFinite()
        {
            return false
        }

        // FogRay reconstructs world positions from the unjittered projection.
        .markBounds(masks, camera.outputProjection, box, -view.center.z - view.extent.z, -view.center.z + view.extent.z, bits)
        return true
    }

    // Marks every block that may overlap the projected box and view-depth interval.
    mtd const markBounds(masks: [..] u32, viewProjection: Matrix4x4, box: WorldBox, near, far: f32, bits: u32)
    {
        if far < .near or near >= .far
        {
            return
        }

        let projected = OccludedDrawBounds.of(box, Matrix4x4.createIdentity(), viewProjection)
        let region    = projected.nearest <= 0 ? TransmissionRegion.full(.columns, .rows)
                        : TransmissionRegion.projected(projected.low, projected.high, .columns, .rows)
        if region.isEmpty()
        {
            return
        }

        let width  = .width()
        let height = .height()
        let firstZ = .slice(near)
        let lastZ  = .slice(far)
        let minZ   = (Math.max(firstZ, 1_u32) - 1) / Side
        let maxZ   = Math.min(lastZ + 1, .slices - 1) / Side
        for z in minZ to maxZ
        {
            for y in region.top / Side to (region.bottom - 1) / Side
            {
                let row = (z * height + y) * width
                for x in region.left / Side to (region.right - 1) / Side
                {
                    masks[row + x] |= bits
                }
            }
        }
    }
}

private struct VisibleFogPuff
{
    importance: f64
    slot:       u32
}

impl ScreenSpaceLighting
{
    // Bins the puffs with the greatest visible optical contribution. All bins for a
    // selected puff share the same three texels of optical data.
    mtd appendFogMedia(camera: *const CameraFrame, grid: FogVolumeGrid, particles: [..] const ParticleVolume, limit: u32, edits: [..] const Matrix4x4)->struct {count: u32, bins: bool}
        where ends .fogVolumeTexels
    {
        let budget = Math.min(limit, ParticleVolume.MaxVisible)
        var selected: [ParticleVolume.MaxVisible] VisibleFogPuff
        var count = 0_u32
        if budget
        {
            let perspective = not camera.isOrthographic()
            var weakest     = 0_u64
            for ref particle, index in particles
            {
                if particle.density <= 0 and particle.emission.isZero()
                {
                    continue
                }

                let extent = Vector3{particle.radius, particle.radius, particle.radius}
                if camera.planes.classify({particle.position, extent}) == .Outside
                {
                    continue
                }

                let depth = -camera.view.transformPoint(particle.position).z
                if depth - particle.radius >= grid.far
                {
                    continue
                }

                // Estimate the screen area and the change in light through a typical chord of the puff.
                // Thick puffs approach full extinction and attenuate their own emission.
                let radius = cast(f64, particle.radius)
                let span   = perspective ? radius / Math.max(cast(f64, depth), radius) : radius
                let tau    = cast(f64, particle.density) * radius
                let peak   = Math.max(particle.emission.x, Math.max(particle.emission.y, particle.emission.z))
                let importance = span * span * (tau + cast(f64, peak) * radius) / (1 + tau)
                let candidate  = VisibleFogPuff{importance, cast(u32, index)}
                if count < budget
                {
                    selected[count] = candidate
                    if importance < selected[weakest].importance
                    {
                        weakest = cast(u64, count)
                    }

                    count += 1
                    continue
                }

                if importance > selected[weakest].importance
                {
                    selected[weakest] = candidate
                    weakest = 0
                    for retained, slot in selected[until count] where retained.importance < selected[weakest].importance
                    {
                        weakest = slot
                    }
                }
            }
        }

        if not count and .previousParticleFog.isEmpty() and not edits.count
        {
            return {0, false}
        }

        for candidate in selected[until count]
        {
            let volume = ref particles[candidate.slot]
            let center = volume.position
            .fogVolumeTexels.add(Vector4{center.x, center.y, center.z, volume.radius})
            .fogVolumeTexels.add(Vector4{volume.emission.x, volume.emission.y, volume.emission.z, volume.density})
            .fogVolumeTexels.add(Vector4{volume.turbulence, volume.noiseScale,
                                         cast(f32, volume.noiseSeed & 0xFFFF), cast(f32, volume.noiseSeed >> 16)})
        }

        let first     = .fogVolumeTexels.count
        let maskCount = grid.length()
        .fogVolumeTexels.resize(first + (maskCount + 3) / 4)
        let words = cast([*] u32, ref .fogVolumeTexels[first])
        let masks = Swag.makeSlice(words, maskCount)
        for sphere in .previousParticleFog
        {
            grid.mark(masks, camera, sphere, Shading.FogParticleHistory)
        }

        .previousParticleFog.clear()
        for candidate, index in selected[until count]
        {
            let volume = ref particles[candidate.slot]
            let sphere = Vector4{volume.position.x, volume.position.y, volume.position.z, volume.radius}
            grid.mark(masks, camera, sphere, Shading.FogParticleHistory | (1_u32 << index))
            .previousParticleFog.add(sphere)
        }

        for shape in edits
        {
            if not grid.markShape(masks, camera, shape, Shading.FogExtinctionChanged)
            {
                // A shape whose bounds cannot be projected can affect any cell.
                for ref mask in masks
                {
                    deref mask |= Shading.FogExtinctionChanged
                }

                break
            }
        }

        return {count, true}
    }
}
