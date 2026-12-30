#global namespace SoftGpu.SoftGpuTests
#global #[Swag.StrictSafety]

using Swag, Core

// A ray through an edge or a vertex that triangles share hits one of them, never none and never two.
//
// The fan turns around a vertex, and the rays aim at points of its edges from places where nothing is
// round. A query that commits nothing counts the candidates.
#test
{
    const Sides = 7_u32
    var random: Random.Generator
    random.seedU64(15)
    var hub = [0.1_f32, 0.2, 0.3]
    var rim: [Sides] [3] f32
    for side in Sides
    {
        let angle = Math.ConstF32.TwoPi * side / Sides
        rim[side] = [hub[0] + 3 * Math.cos(angle), hub[1] + 3 * Math.sin(angle), hub[2] + 0.3 * (side % 3)]
    }

    var fan: Gpu.SoftGpu.Ray.BottomLevel
    fan.addGeometry(false)
    for side in Sides
    {
        fan.addTriangle(hub, rim[side], rim[(side + 1) % Sides])
    }

    fan.build(ref buildTree)
    var top: Gpu.SoftGpu.Ray.TopLevel
    top.addInstance({toWorld: placed(0, 0, 0), mask: 1, level: ref fan})
    top.build(ref buildTree)
    for index in 20000_u32
    {
        // A point of a spoke, or the hub itself one time in eight.
        let end    = rim[index % Sides]
        let along  = index % 8 ? random.nextF32() * 0.75 : 0
        let origin = [random.nextF32() * 2 - 1, random.nextF32() * 2 - 1, -4 - random.nextF32()]
        var direction: [3] f32
        for axis in 3
        {
            direction[axis] = hub[axis] + (end[axis] - hub[axis]) * along - origin[axis]
        }

        var query: Gpu.SoftGpu.Ray.Query
        query.begin(ref top, 0, 1, origin, 0, direction, 2)
        var hits = 0
        while query.proceed()
        {
            hits += 1
        }

        Swag.require(hits == 1)
    }
}

// Rays exactly on the shared edges and the shared vertex of a grid along the axes.
#test
{
    var grid: Gpu.SoftGpu.Ray.BottomLevel
    grid.addGeometry(false)
    for y in 4_u32
    {
        for x in 4_u32
        {
            let a = [cast(f32, x), cast(f32, y), 0]
            let b = [cast(f32, x + 1), cast(f32, y), 0]
            let c = [cast(f32, x), cast(f32, y + 1), 0]
            let d = [cast(f32, x + 1), cast(f32, y + 1), 0]
            grid.addTriangle(a, b, c)
            grid.addTriangle(b, d, c)
        }
    }

    grid.build(ref buildTree)
    var top: Gpu.SoftGpu.Ray.TopLevel
    top.addInstance({toWorld: placed(0, 0, 0), mask: 1, level: ref grid})
    top.build(ref buildTree)
    for y in 1_u32 until 16
    {
        for x in 1_u32 until 16
        {
            for z in [-1_f32, 1]
            {
                var query: Gpu.SoftGpu.Ray.Query
                query.begin(ref top, 0, 1, [cast(f32, x) / 4, cast(f32, y) / 4, z], 0, [0, 0, -z], 2)
                var hits = 0
                while query.proceed()
                {
                    hits += 1
                }

                Swag.require(hits == 1)
            }
        }
    }
}

// The closest hit depends on neither the hierarchy nor an update of it, down to the triangle chosen
// among several at the same distance.
#test
{
    const Triangles = 300
    var random: Random.Generator
    random.seedU64(4)

    func fill(level: *Gpu.SoftGpu.Ray.BottomLevel, corners: *const Array!{#type [3] f32})
    {
        level.clear()
        level.addGeometry(true)
        for triangle in corners.count / 3
        {
            // Every triangle is there twice.
            for _ in 2
            {
                level.addTriangle(corners[triangle * 3], corners[triangle * 3 + 1], corners[triangle * 3 + 2])
            }
        }
    }

    func point(random: *Random.Generator, scale: f32)->[3] f32
    {
        return [(random.nextF32() - 0.5) * scale, (random.nextF32() - 0.5) * scale, (random.nextF32() - 0.5) * scale]
    }

    var first, last: Array!{#type [3] f32}
    for _ in Triangles
    {
        let start = point(ref random, 10)
        let end   = point(ref random, 10)
        for _ in 3
        {
            let shift = point(ref random, 2)
            first.add([start[0] + shift[0], start[1] + shift[1], start[2] + shift[2]])
            last.add([end[0] + shift[0], end[1] + shift[1], end[2] + shift[2]])
        }
    }

    // One level is built in place, one is moved there, and one is a list.
    var levels: [3] Gpu.SoftGpu.Ray.BottomLevel
    fill(ref levels[0], ref last)
    levels[0].build(ref buildTree)
    fill(ref levels[1], ref first)
    levels[1].build(ref buildTree)
    fill(ref levels[1], ref last)
    levels[1].update(ref buildTree)
    fill(ref levels[2], ref last)
    levels[2].build(ref buildList)
    Swag.require(levels[0].hierarchy.nodes.count > 100)

    let turned = [0.6_f32, -0.8, 0, 1, 0.8, 0.6, 0, -2, 0, 0, 1.5, 3]
    var tops: [3] Gpu.SoftGpu.Ray.TopLevel
    for index in 3
    {
        for transform in [placed(0, 0, 0), turned, placed(0, 0, 0)]
        {
            tops[index].addInstance({toWorld: transform, mask: 1, level: ref levels[index]})
        }

        tops[index].build(index == 2 ? ref buildList : ref buildTree)
    }

    var hits = 0
    for _ in 2000
    {
        let origin    = point(ref random, 30)
        let target    = point(ref random, 10)
        let direction = [target[0] - origin[0], target[1] - origin[1], target[2] - origin[2]]
        var found: [3] Gpu.SoftGpu.Ray.Hit
        for index in 3
        {
            var query: Gpu.SoftGpu.Ray.Query
            query.begin(ref tops[index], 0, 1, origin, 0, direction, 100)
            Swag.require(not query.proceed())
            found[index] = query.committed
        }

        for index in 1 until 3
        {
            Swag.require(found[index].kind == found[0].kind)
            Swag.require(cast #bit (u32, found[index].t) == cast #bit (u32, found[0].t))
            Swag.require(found[index].instance == found[0].instance and found[index].primitive == found[0].primitive)
        }

        if found[0].kind == .Triangle
        {
            // The first of the two copies, and the first of the two instances in the same place.
            Swag.require(found[0].primitive % 2 == 0 and found[0].instance != 2)
            hits += 1
        }
    }

    Swag.require(hits > 500 and hits < 2000)
}

// Primitives and rays that are not valid hit nothing, and an update that revives one builds again.
#test
{
    var level: Gpu.SoftGpu.Ray.BottomLevel
    level.addGeometry(true)
    level.addTriangle([Swag.F32.NaN, 0, 0], [1, 0, 0], [0, 1, 0])
    level.addTriangle([0, 0, 1], [0, 0, 1], [0, 1, 1])
    level.build(ref buildTree)
    var top: Gpu.SoftGpu.Ray.TopLevel
    top.addInstance({toWorld: placed(0, 0, 0), mask: 1, level: ref level})
    top.build(ref buildTree)

    func hits(top: *const Gpu.SoftGpu.Ray.TopLevel, direction: [3] f32, tMin, tMax: f32)->bool
    {
        var query: Gpu.SoftGpu.Ray.Query
        query.begin(top, 0, 1, [0.25, 0.25, -1], tMin, direction, tMax)
        discard query.proceed()
        return query.committed.kind != .None
    }

    Swag.require(not hits(ref top, [0, 0, 1], 0, 10))
    level.clear()
    level.addGeometry(true)
    level.addTriangle([0, 0, 0], [1, 0, 0], [0, 1, 0])
    level.addTriangle([0, 0, 1], [0, 0, 1], [0, 1, 1])
    level.update(ref buildTree)
    top.update(ref buildTree)
    Swag.require(hits(ref top, [0, 0, 1], 0, 10))
    Swag.require(hits(ref top, [0, 0, 1], 0, Swag.F32.Inf))
    Swag.require(not hits(ref top, [0, 0, 0], 0, 10))
    Swag.require(not hits(ref top, [0, 0, 1], -1, 10))
    Swag.require(not hits(ref top, [0, 0, 1], 10, 0))
    Swag.require(not hits(ref top, [0, 0, 1], 0, Swag.F32.NaN))
    Swag.require(not hits(ref top, [Swag.F32.NaN, 0, 1], 0, 10))
}
