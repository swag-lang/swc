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
    const Side    = 8_u32
    const History = 1_u32 << 16    // Rejects history where current or previous particle media can contribute.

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

impl ScreenSpaceLighting
{
    // Bins only the nearest visible puff candidates in the existing fog grid. A volume
    // listed in several bins uses the same three texels of optical data in all of them.
    mtd appendParticleFog(camera: *const CameraFrame, grid: FogVolumeGrid, particles: [..] const ParticleVolume, limit: u32)->struct {count: u32, bins: bool}
        where ends .fogVolumeTexels
    {
        let budget = Math.min(limit, ParticleVolume.MaxVisible)
        var selected: Array!{FogVolumeCandidate}
        if budget
        {
            let eye      = camera.view.inverted().transformPoint({})
            var farthest = 0_u64
            for ref particle, index in particles
            {
                if particle.density <= 0 and particle.emission.isZero()
                {
                    continue
                }

                let extent = Vector3{particle.radius, particle.radius, particle.radius}
                if camera.planes.classify({particle.position, extent}) == .Outside or
                   -camera.view.transformPoint(particle.position).z - particle.radius >= grid.far
                {
                    continue
                }

                let distance = (particle.position - eye).length() - particle.radius
                if selected.count < budget
                {
                    selected.add({distance, cast(u32, index)})
                    if distance > selected[farthest].distance
                    {
                        farthest = selected.count - 1
                    }

                    continue
                }

                if distance < selected[farthest].distance
                {
                    selected[farthest] = {distance, cast(u32, index)}
                    farthest = 0
                    for candidate, slot in selected where candidate.distance > selected[farthest].distance
                    {
                        farthest = slot
                    }
                }
            }
        }

        let count = cast(u32, selected.count)
        if not count and .previousParticleFog.isEmpty()
        {
            return {0, false}
        }

        for candidate in selected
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
            grid.mark(masks, camera, sphere, FogVolumeGrid.History)
        }

        .previousParticleFog.clear()
        for candidate, index in selected
        {
            let volume = ref particles[candidate.slot]
            let sphere = Vector4{volume.position.x, volume.position.y, volume.position.z, volume.radius}
            grid.mark(masks, camera, sphere, FogVolumeGrid.History | (1_u32 << index))
            .previousParticleFog.add(sphere)
        }

        return {count, true}
    }
}
