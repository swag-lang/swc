#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Probe updates use the software BVH when ray queries are unavailable, but still need compute
// shaders, storage buffers and storage textures.
#test
{
    var features: DeviceFeatures
    features.compute = true
    features.storageBuffers = true
    features.storageTextures = true
    Swag.require(GlobalIllumination.supports(features))

    features.compute = false
    Swag.require(not GlobalIllumination.supports(features))
    features.compute = true
    features.storageBuffers = false
    Swag.require(not GlobalIllumination.supports(features))
    features.storageBuffers = true
    features.storageTextures = false
    Swag.require(not GlobalIllumination.supports(features))
}

// A volume of two cascades of 4 by 3 by 5 probes, one meter apart in the first.
func smallVolume()->ProbeVolume
{
    var settings: GlobalIlluminationSettings
    settings.probeCounts  = [4, 3, 5]
    settings.cascades     = 2
    settings.raysPerProbe = 64
    settings.rayBudget    = 64 * 7
    var result: ProbeVolume
    result.setLayout(settings)
    return result
}

// Every probe has one storage slot, one grid coordinate inside its cascade and one atlas tile.
#test
{
    var volume = smallVolume()
    volume.follow({0.5, 1.2, -3.7})
    Swag.require(volume.probeCount() == 120)

    let size = volume.atlasSize(ProbeVolume.IrradianceTexels)
    Swag.require(size.width == 12 * 10 and size.height == 10 * 10)

    var tiles: Array!{u64}
    for index in volume.probeCount()
    {
        let cascade = volume.cascadeOf(index)
        Swag.require(volume.indexOf(cascade, volume.storageOf(index)) == index)
        Swag.require(volume.indexAt(cascade, volume.gridOf(index)) == index)

        let tile = volume.tileOrigin(index, ProbeVolume.IrradianceTexels)
        Swag.require(tile.x % 10 == 1 and tile.y % 10 == 1)
        Swag.require(tile.x + 9 <= size.width and tile.y + 9 <= size.height)
        let key = cast(u64, tile.x) << 32 | tile.y
        Swag.require(not tiles.contains(key), "two probes share an atlas tile")
        tiles.add(key)
    }
}

// The cascades center on the eye, and moving by one probe of a cascade replaces only the plane of
// probes that leaves it: every other probe keeps its slot, and so its maps.
#test
{
    var volume = smallVolume()
    volume.follow({0.5, 1.2, -3.7})
    Swag.require(volume.origins[0][0] == -2 and volume.origins[0][1] == 0 and volume.origins[0][2] == -6)
    Swag.require(volume.origins[1][0] == -2 and volume.origins[1][1] == -1 and volume.origins[1][2] == -4)
    Swag.require(volume.position(volume.indexAt(1, [-2, -1, -4])) == Vector3{-4, -2, -8})
    Swag.require(volume.follow({1.05, 1.2, -3.7}) == 0)
    Swag.require(volume.follow({0.95, 1.2, -3.7}) == 0)

    var before: Array!{[3] s32}
    for index in volume.probeCount()
    {
        before.add(volume.gridOf(index))
    }

    Swag.require(volume.follow({1.5, 1.2, -3.7}) == 1)
    var moved = 0
    for index in volume.probeCount()
    {
        let grid = volume.gridOf(index)
        if grid[0] != before[index][0] or grid[1] != before[index][1] or grid[2] != before[index][2]
        {
            // The leaving plane, X = -2, comes back on the far side, X = 2.
            Swag.require(volume.cascadeOf(index) == 0 and before[index][0] == -2 and grid[0] == 2)
            moved += 1
        }
    }

    Swag.require(moved == 3 * 5)

    // A small reversal after scrolling keeps the new plane until the eye leaves the margin.
    Swag.require(volume.follow({0.95, 1.2, -3.7}) == 0)

    // Back where it was, every probe returns to its first coordinate.
    volume.follow({0.5, 1.2, -3.7})
    for index in volume.probeCount()
    {
        let grid = volume.gridOf(index)
        Swag.require(grid[0] == before[index][0] and grid[1] == before[index][1] and grid[2] == before[index][2])
    }

    Swag.require(volume.indexAt(0, [-3, 0, -6]) == Swag.U32.Max)
    Swag.require(volume.indexAt(0, [2, 0, -6]) == Swag.U32.Max)
}

// The ray budget updates the probes in turn, each once per round.
#test
{
    var volume = smallVolume()
    Swag.require(volume.probesPerFrame == 7)
    var counts: Array!{u32}
    counts.resize(volume.probeCount())
    let frames = (volume.probeCount() + 6) / 7
    for frames
    {
        let batch = volume.schedule()
        for slot in batch.count
        {
            counts[(batch.first + slot) % volume.probeCount()] += 1
        }
    }

    for count in counts
    {
        Swag.require(count == 1 or count == 2)
    }

    Swag.require(volume.needsLayout({probeCounts: [4, 3, 5], cascades: 2, raysPerProbe: 64, rayBudget: 64 * 7}) == false)
    Swag.require(volume.needsLayout({probeCounts: [4, 3, 5], cascades: 3, raysPerProbe: 64, rayBudget: 64 * 7}))
}

// The octahedral map covers the sphere and returns every direction it encodes.
#test
{
    var noise: TestNoise
    for 500
    {
        let direction = Vector3{noise.range(-1, 1), noise.range(-1, 1), noise.range(-1, 1)}
        if direction.lengthSquared() < 1e-4
        {
            continue
        }

        let unit = direction.normalized()
        let p    = octahedralEncode(unit)
        Swag.require(Math.abs(p.x) <= 1 and Math.abs(p.y) <= 1)
        Swag.require(octahedralDecode(p).isEqualEpsilon(unit, 1e-4))
    }

    Swag.require(octahedralEncode({0, 0, 1}) == Vector2{0, 0})
    Swag.require(octahedralDecode({1, 1}).isEqualEpsilon({0, 0, -1}, 1e-5))
}

// Returns the point of the octahedral square that `p`, just past its edge, stands for: an edge
// folds onto itself, mirrored, and a corner onto the opposite one.
func unfold(p: Vector2)->Vector2
{
    var q = p
    if q.x < -1
    {
        q = {-2 - q.x, -q.y}
    }
    else if q.x > 1
    {
        q = {2 - q.x, -q.y}
    }

    if q.y < -1
    {
        q = {-q.x, -2 - q.y}
    }
    else if q.y > 1
    {
        q = {-q.x, 2 - q.y}
    }

    return q
}

// Each border texel repeats the interior texel the sphere puts beyond the edge: the direction of
// its source is the nearest interior direction to the one a quarter texel past the edge.
#test
{
    let texels = ProbeVolume.IrradianceTexels
    let last   = cast(s32, texels) - 1
    for y in -1 to cast(s32, texels)
    {
        for x in -1 to cast(s32, texels)
        {
            if x >= 0 and x <= last and y >= 0 and y <= last
            {
                continue
            }

            let edge   = Vector2{Math.clamp(cast(f32, x), -0.75, cast(f32, last) + 0.75), Math.clamp(cast(f32, y), -0.75, cast(f32, last) + 0.75)}
            let wanted = octahedralDecode(unfold({(edge.x + 0.5) / texels * 2 - 1, (edge.y + 0.5) / texels * 2 - 1}))
            let source = octahedralBorderSource(x, y, texels)
            let found  = octahedralDecode(octahedralTexelCenter(cast(u32, source.x), cast(u32, source.y), texels))
            var best   = 0_f32
            for sy in texels
            {
                for sx in texels
                {
                    best = Math.max(best, octahedralDecode(octahedralTexelCenter(sx, sy, texels)).dot(wanted))
                }
            }

            Swag.require(found.dot(wanted) >= best - 1e-4, "a border texel repeats the wrong interior texel")
        }
    }
}

// Ray directions: the fixed rays never turn, the others turn with the frame, and the rows the
// shaders read turn them the same way.
#test
{
    let first  = ProbeVolume.rayRotation(1)
    let second = ProbeVolume.rayRotation(2)
    Swag.require(Math.abs(first.length() - 1) < 1e-4 and Math.abs(second.length() - 1) < 1e-4)
    Swag.require(Math.abs(first.dot(second)) < 0.9999)

    var sum: Vector3
    for ray in 128
    {
        let a = ProbeVolume.rayDirection(ray, 128, first)
        let b = ProbeVolume.rayDirection(ray, 128, second)
        Swag.require(Math.abs(a.length() - 1) < 1e-4)
        Swag.require((ray < ProbeVolume.FixedRays) == a.isEqualEpsilon(b, 1e-6))
        if ray >= ProbeVolume.FixedRays
        {
            sum += sphericalFibonacci(ray - ProbeVolume.FixedRays, 128 - ProbeVolume.FixedRays)
        }
    }

    Swag.require(sum.length() < 0.5, "the spiral does not spread its points evenly")

    var volume = smallVolume()
    var gpu: GpuProbeVolume
    volume.fillConstants(ref gpu, {}, 0, 2)
    for ray in ProbeVolume.FixedRays until 64
    {
        let d        = sphericalFibonacci(ray - ProbeVolume.FixedRays, 64 - ProbeVolume.FixedRays)
        let r        = gpu.rotation
        let shader   = Vector3{r[0] * d.x + r[1] * d.y + r[2] * d.z, r[4] * d.x + r[5] * d.y + r[6] * d.z, r[8] * d.x + r[9] * d.y + r[10] * d.z}
        Swag.require(shader.isEqualEpsilon(ProbeVolume.rayDirection(ray, 64, second), 1e-4))
    }
}

// Classification and relocation of a probe from what its fixed rays found.
#test
{
    // Inside a wall: most rays hit back faces. The probe crosses the nearest one and is inactive.
    var inside = ProbeSurroundings{backfaces: 20, rays: 32, nearestBack: 0.1, nearestBackRay: {1, 0, 0}, nearCell: true}
    Swag.require(inside.classified() == .Inactive)
    let crossed = inside.relocated({}, 1)
    Swag.require(Math.abs(crossed.x - 0.2) < 1e-5 and crossed.y == 0 and crossed.z == 0)

    // In open space: no surface in its cell.
    var open = ProbeSurroundings{rays: 32, nearestFront: 3, nearestFrontRay: {0, -1, 0}, farthestFront: 9, farthestFrontRay: {0, 1, 0}}
    Swag.require(open.classified() == .Inactive)
    Swag.require(open.relocated({}, 1) == Vector3{})

    // Near a floor: active, and it moves up, away from the floor, by what keeps it at the minimum.
    var floor = ProbeSurroundings{rays: 32, nearestFront: 0.1, nearestFrontRay: {0, -1, 0}, farthestFront: 2, farthestFrontRay: {0, 1, 0}, nearCell: true}
    Swag.require(floor.classified() == .Active)
    let lifted = floor.relocated({}, 1)
    Swag.require(Math.abs(lifted.y - 0.2) < 1e-5 and Math.abs(lifted.x) < 1e-6)

    // The offset never leaves the probe's half cell.
    let far = inside.relocated({0.4, 0, 0}, 1)
    Swag.require(Math.abs(far.x - 0.45) < 1e-5)
}
