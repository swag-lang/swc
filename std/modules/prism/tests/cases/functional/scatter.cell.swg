#global #[Swag.StrictSafety]
#global private

using Core, Core.Math, Core.Errors

const CellSize = 8_f32
const Cells: [4] WorldCell        = [{-1, -1}, {-1, 0}, {0, -1}, {0, 0}]
const Flat:  [2] Scatter.Triangle = [{{0, 0, 0}, {0, 0, CellSize}, {CellSize, 0, 0}},
                                     {{CellSize, 0, 0}, {0, 0, CellSize}, {CellSize, 0, CellSize}}]

func receiver(cell: WorldCell)->[..] const Scatter.Triangle fail
{
    if cell.x < -1 or cell.x > 0 or cell.z < -1 or cell.z > 0
    {
        return []
    }

    return Flat
}

func habitatReceiver(cell: WorldCell)->[..] const Scatter.Triangle fail
{
    const Slope: [2] Scatter.Triangle = [{{0, 0, 0}, {0, 2, CellSize}, {CellSize, 0, 0}},
                                         {{CellSize, 0, 0}, {0, 2, CellSize}, {CellSize, 2, CellSize}}]
    if cell.z == 0 and cell.x >= -1 and cell.x <= 0
    {
        return Slope
    }

    return try receiver(cell)
}

func habitatAt(cell: WorldCell, p: Vector3, speciesIndex: u32)->f32 fail
{
    let x = cell.x * CellSize + p.x
    let z = cell.z * CellSize + p.z
    if Math.abs(x) < 1 and Math.abs(z) < 2
    {
        return 0
    }

    let moisture = Math.clamp(0.5 - z / 8, 0, 1)
    return speciesIndex == 0 ? moisture : 1 - moisture
}

struct Candidate
{
    ground:   Vector3
    radius:   f32
    priority: u64
}

#test
{
    const Seed = 827_u32
    var catalog: Scene
    catalog.meshes.add({})
    catalog.meshes.add({})
    let species = [Scatter.Prototype{mesh: 0, minScale: 0.8, maxScale: 1.2, exclusionRadius: 0.65},
                   {mesh: 1, minScale: 0.4, maxScale: 0.7, exclusionRadius: 0.33}]
    let plain = [Scatter.Prototype{mesh: 0, minScale: 0.8, maxScale: 1.2},
                 {mesh: 1, minScale: 0.4, maxScale: 0.7}]
    let options = Scatter.CellOptions{cellSize: CellSize, layer: {density: 0.5, seed: Seed}}

    // Enumerate a combined region once and resolve every pair independently of the bins.
    var all:        Array!{Candidate}
    var unfiltered: [4] Array!{StreamCellPlacement}
    for cell, index in Cells
    {
        let uncooked = expect Scatter.cookCell(ref catalog, cell, ref receiver, plain, options)
        unfiltered[index].add(uncooked.placements.toSlice())
        let seed = Hash.murmur3(cell.id(), cast(u64, Seed))
        Swag.require(uncooked.candidates == 32 and uncooked.placements.count == 32)
        for placement, order in uncooked.placements
        {
            let local = placement.transform.transformPoint(Vector3.Zero)
            let world = local + Vector3{cell.x * CellSize, 0, cell.z * CellSize}
            let scale = placement.transform.transformDirection(Vector3.UnitX).length()
            all.add({world, species[placement.mesh].exclusionRadius * scale, Hash.murmur3(seed, order)})
        }
    }

    var surviving: Array!{Candidate}
    var rejected:  u32
    for order in [3_u32, 0, 2, 1]
    {
        let cooked = expect Scatter.cookCell(ref catalog, Cells[order], ref receiver, species, options)
        let cap    = expect Scatter.cookCell(ref catalog, Cells[order], ref receiver, species, {cellSize: CellSize, layer: {density: 0.5, seed: Seed, maxInstances: 3}})
        Swag.require(cooked.candidates == 32 and cooked.habitatRejected == 0 and cooked.budgetRejected == 0)
        Swag.require(cap.spacingRejected == cooked.spacingRejected and cap.budgetRejected + cap.placements.count == cooked.placements.count)
        var next = 0_u64
        for candidate, index in all[order * 32 until (order + 1) * 32]
        {
            var covered = false
            for other in all where other.priority > candidate.priority
            {
                let delta  = candidate.ground - other.ground
                let radius = candidate.radius + other.radius
                if delta.x * delta.x + delta.z * delta.z < radius * radius
                {
                    covered = true
                    break
                }
            }

            if not covered
            {
                Swag.require(cooked.placements[next].mesh == unfiltered[order][index].mesh)
                Swag.require(cooked.placements[next].transform.transformPoint(Vector3.Zero) ==
                             unfiltered[order][index].transform.transformPoint(Vector3.Zero))
                surviving.add(candidate)
                next += 1
            }
        }

        Swag.require(next == cooked.placements.count and 32 - next == cooked.spacingRejected)
        rejected += cooked.spacingRejected
    }

    Swag.require(rejected > 0 and surviving.count + rejected == all.count)
    for candidate, index in surviving
    {
        for other, later in surviving where later > index
        {
            let delta  = candidate.ground - other.ground
            let radius = candidate.radius + other.radius
            Swag.require(delta.x * delta.x + delta.z * delta.z >= radius * radius)
        }
    }
}

#test
{
    var catalog: Scene
    catalog.meshes.add({})
    catalog.meshes.add({})
    let species = [Scatter.Prototype{mesh: 0, exclusionRadius: 0.08},
                   {mesh: 1, exclusionRadius: 0.08}]
    let painted = func||(cell: WorldCell, p: Vector3, speciesIndex: u32)->f32 fail
    {
        let point = Vector2{cell.x * CellSize + p.x, cell.z * CellSize + p.z}
        if (point - Vector2{0, 4}).length() < 1
        {
            return 0
        }

        return try habitatAt(cell, p, speciesIndex)
    }

    var removed = 0_u32
    for cell in Cells
    {
        let normal = expect Scatter.cookCell(ref catalog, cell, ref habitatReceiver, species, {cellSize: CellSize, layer: {density: 16, seed: 86}, habitat: ref habitatAt})
        let edited = expect Scatter.cookCell(ref catalog, cell, ref habitatReceiver, species, {cellSize: CellSize, layer: {density: 16, seed: 86}, habitat: painted})
        Swag.require(normal.candidates >= 1024 and
                     normal.candidates <= 1056 and
                     normal.habitatRejected > 0 and
                     normal.budgetRejected == 0)
        Swag.require(edited.habitatRejected >= normal.habitatRejected)
        removed += edited.habitatRejected - normal.habitatRejected
        var preferred, opposite: u32
        var unchanged: Array!{Vector3}
        for placement in normal.placements
        {
            let p = placement.transform.transformPoint(Vector3.Zero)
            let x = cell.x * CellSize + p.x
            let z = cell.z * CellSize + p.z
            Swag.require(Math.abs(x) >= 1 or Math.abs(z) >= 2)
            if placement.mesh == (z < 0 ? 0 : 1)
            {
                preferred += 1
            }
            else
            {
                opposite += 1
            }

            if (Vector2{x, z} - Vector2{0, 4}).length() >= 1.16
            {
                unchanged.add(p)
            }
        }

        Swag.require(preferred > 3 * opposite and opposite > 0)
        var next = 0_u64
        for placement in edited.placements
        {
            let p     = placement.transform.transformPoint(Vector3.Zero)
            let point = Vector2{cell.x * CellSize + p.x, cell.z * CellSize + p.z}
            if (point - Vector2{0, 4}).length() >= 1.16
            {
                Swag.require(unchanged[next] == p)
                next += 1
            }
        }

        Swag.require(next == unchanged.count)
    }

    Swag.require(removed > 0)
}
