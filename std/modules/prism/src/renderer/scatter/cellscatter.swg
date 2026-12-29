#global #[Swag.StrictSafety]
#global public
#global namespace Scatter

using Core, Core.Math, Core.Errors

// Supplies the receiver of one absolute grid cell to [[Prism.Scatter.cookCell]].
//
// Return triangles whose X and Z corners are in [0, cellSize]. An absent cell has no triangles.
// Keep the borrowed triangle storage valid until the next receiver call.
alias CellReceiver = func||(WorldCell)->[..] const Triangle fail

// Returns a candidate's probability of surviving the habitat mask, in [0, 1].
//
// The position is relative to the given grid cell. `species` indexes the input prototype slice.
// Return the same value for the same inputs during independent cooks of adjacent cells.
alias HabitatMask = func||(cell: WorldCell, position: Vector3, species: u32)->f32 fail

// Defines the grid and preparation limits of a scatter layer.
struct CellOptions
{
    public
    {
        cellSize:  f32                   // Positive horizontal side length in world units.
        layer:     Options               // Placement density, seed, slope threshold and per-cell output cap.
        habitat:   maybe HabitatMask     // Optional continuous mask evaluated before spacing.
        workLimit: u32 = 1_000_000       // Maximum receiver calls plus planned candidates for this cook.
    }
}

// Contains one cooked cell and its placement counts before and after each filter.
struct CellCook
{
    public
    {
        placements:      Array!{StreamCellPlacement}     // Owned transforms and catalog-local mesh indices.
        candidates:      u32     // Candidates owned by this cell after face and slope filtering.
        habitatRejected: u32     // Owned candidates rejected by the habitat mask.
        spacingRejected: u32     // Owned candidates suppressed by higher-priority neighbors.
        budgetRejected:  u32     // Remaining owned candidates clipped by the cell output cap.
    }
}

// Cooks the placements owned by `cell` with deterministic cross-cell spacing.
//
// Use the same grid, seed, prototype order, receiver and habitat for all cells in a layer.
// Ownership is half-open along X and Z. The halo is sampled through `receiver` and only
// centres in `cell` can be emitted. A candidate loses to any higher-priority candidate
// within the sum of their scaled radii. Separate layers can overlap. Changes to the habitat
// can affect spacing within the maximum interaction distance. The output cap is applied last.
// Fails for invalid settings, receivers or mask values, or if the cook exceeds `workLimit`.
func cookCell(catalog: *const Scene, cell: WorldCell, receiver: CellReceiver, prototypes: [..] const Prototype, options: CellOptions)->CellCook fail
{
    try validatePlacementOptions(options.layer)
    if not Math.isFinite(options.cellSize) or options.cellSize <= 0 or not options.workLimit
    {
        fail BadParameterError{"Scatter cell size or work limit is out of range"}
    }

    let palette   = try Palette.create(catalog, prototypes)
    var maxRadius = 0.0_f64
    for prototype in prototypes
    {
        if not Math.isFinite(prototype.exclusionRadius) or prototype.exclusionRadius < 0
        {
            fail BadParameterError{"Scatter exclusion radius is invalid"}
        }

        maxRadius = Math.max(maxRadius, cast(f64, prototype.exclusionRadius) * prototype.maxScale)
    }

    let diameter = 2 * maxRadius
    let size     = cast(f64, options.cellSize)
    let reach    = Math.ceil(diameter / size)
    if reach > options.workLimit
    {
        fail BadParameterError{"Scatter cell halo exceeds the work limit"}
    }

    let rings = cast(s64, reach)
    let x     = cast(s64, cell.x)
    let z     = cast(s64, cell.z)
    let minX  = Math.max(x - rings, Swag.S32.Min)
    let minZ  = Math.max(z - rings, Swag.S32.Min)
    let maxX  = Math.min(x + rings, Swag.S32.Max)
    let maxZ  = Math.min(z + rings, Swag.S32.Max)
    let rows  = cast(u64, maxX - minX + 1)
    let cols  = cast(u64, maxZ - minZ + 1)
    if rows > options.workLimit / cols
    {
        fail BadParameterError{"Scatter cell halo exceeds the work limit"}
    }

    var cook = CellPlanner{cell: cell, options: options, palette: ref palette, remaining: options.workLimit,
                           distance: diameter, binWidth: Math.max(diameter, size / 65_536)}
    try cook.sample(cell, receiver)
    let owned = cook.points.count
    if not owned
    {
        return #move cook.result
    }

    for nx in minX to maxX
    {
        for nz in minZ to maxZ where nx != x or nz != z
        {
            let neighbor = WorldCell{cast(s32, nx), cast(s32, nz)}
            try cook.sample(neighbor, receiver)
        }
    }

    cook.finish(owned)
    return #move cook.result
}

private struct CellPoint
{
    owner:     WorldCell
    transform: Transform3
    mesh:      u32
    order:     u32
    priority:  u64
    radius:    f64
    bin:       WorldCell
    next:      u32 = Swag.U32.Max
}

private struct CellPlanner
{
    cell:      WorldCell
    options:   CellOptions
    #[Swag.View]
    palette:   *const Palette
    remaining: u32
    distance:  f64
    binWidth:  f64
    points:    Array!{CellPoint}
    bins:      HashTable!{u64, u32}
    result:    CellCook
}

private impl CellPlanner
{
    mtd sample(owner: WorldCell, receiver: CellReceiver) fail
    {
        if not .remaining
        {
            fail BadParameterError{"Scatter cell candidates exceed the work limit"}
        }

        .remaining -= 1
        let triangles = try receiver(owner)
        let size      = .options.cellSize
        for triangle in triangles
        {
            for corner in [triangle.a, triangle.b, triangle.c]
            {
                if corner.x < 0 or corner.x > size or corner.z < 0 or corner.z > size
                {
                    fail BadParameterError{"Scatter receiver extends outside its cell"}
                }
            }
        }

        let rules = .options.layer
        let seed  = Hash.murmur3(owner.id(), cast(u64, rules.seed))
        var plan  = try Plan.create(triangles, {rules.density, cast(u32, seed >> 32), Swag.U32.Max, rules.minUpDot})
        if plan.count > .remaining
        {
            fail BadParameterError{"Scatter cell candidates exceed the work limit"}
        }

        .remaining -= plan.count
        if not plan.count
        {
            return
        }

        var nodes: Array!{Node}
        nodes.resize(.palette.prototypes.count)
        plan.appendSamples(.palette, nodes.toSlice(), plan.count, [])
        let central = owner.id() == .cell.id()
        let originX = (cast(s64, owner.x) - .cell.x) * cast(f64, size)
        let originZ = (cast(s64, owner.z) - .cell.z) * cast(f64, size)
        var order   = 0_u32
        for ref node, species in nodes
        {
            let prototype = ref .palette.prototypes[species]
            for transform in node.instances
            {
                let ordinal = order
                order += 1
                let p = transform.position
                if p.x < 0 or p.x >= size or p.z < 0 or p.z >= size
                {
                    continue
                }

                let x = originX + p.x
                let z = originZ + p.z
                if x < -.distance or x > size + .distance or z < -.distance or z > size + .distance
                {
                    continue
                }

                .result.candidates += central ? 1 : 0
                let priority = Hash.murmur3(seed, cast(u64, ordinal))
                if let habitat = .options.habitat
                {
                    let weight = try habitat(owner, p, cast(u32, species))
                    if not Math.isFinite(weight) or weight < 0 or weight > 1
                    {
                        fail BadParameterError{"Scatter habitat probability is out of range"}
                    }

                    let chance = cast(f32, Hash.murmur3(priority ^ 0x85D1_E238_3089_5B7C_u64) >> 40) / Shading.ScatterUnit
                    if chance >= weight
                    {
                        .result.habitatRejected += central ? 1 : 0
                        continue
                    }
                }

                let bin    = WorldCell{cast(s32, Math.floor(x / .binWidth)), cast(s32, Math.floor(z / .binWidth))}
                let radius = cast(f64, prototype.exclusionRadius) * transform.scale.x
                var point  = CellPoint{owner, transform, prototype.mesh, ordinal, priority, radius, bin}
                if .distance
                {
                    let key = bin.id()
                    if let previous = .bins.tryFind(key)
                    {
                        point.next = previous.value
                    }

                    discard .bins.add(key, cast(u32, .points.count))
                }

                .points.add(point)
            }
        }
    }

    mtd overlaps(point: *const CellPoint)->bool
    {
        let size = cast(f64, .options.cellSize)
        for x in point.bin.x - 1 to point.bin.x + 1
        {
            for z in point.bin.z - 1 to point.bin.z + 1
            {
                let bin = WorldCell{cast(s32, x), cast(s32, z)}
                if let head = .bins.tryFind(bin.id())
                {
                    var index = head.value
                    while index != Swag.U32.Max
                    {
                        let other = ref .points[index]
                        index = other.next
                        let a      = point.owner.id()
                        let b      = other.owner.id()
                        let higher = other.priority > point.priority or
                                     (other.priority == point.priority and (b < a or (b == a and other.order < point.order)))
                        if higher
                        {
                            let dx = (cast(s64, point.owner.x) - other.owner.x) * size +
                                     (cast(f64, point.transform.position.x) - other.transform.position.x)
                            let dz = (cast(s64, point.owner.z) - other.owner.z) * size +
                                     (cast(f64, point.transform.position.z) - other.transform.position.z)
                            let radius = point.radius + other.radius
                            if dx * dx + dz * dz < radius * radius
                            {
                                return true
                            }
                        }
                    }
                }
            }
        }

        return false
    }

    mtd finish(owned: u64)
    {
        let cap = .options.layer.maxInstances
        .result.placements.reserve(Math.min(owned, cap))
        for i in owned
        {
            let point = ref .points[i]
            if .distance and .overlaps(point)
            {
                .result.spacingRejected += 1
            }
            else if .result.placements.count == cap
            {
                .result.budgetRejected += 1
            }
            else
            {
                .result.placements.add({point.mesh, point.transform.toMatrix4x4()})
            }
        }
    }
}
