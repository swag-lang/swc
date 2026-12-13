#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// Every index is chosen with the probability of its weight, as the thresholds and aliases give
// it and as the stored probability says.
#test
{
    var table:   AliasTable
    let weights: [6] f32 = [1, 0, 3, 0.5, 7, 0.25]
    table.build(weights)
    Swag.require(Math.abs(table.total - 11.75) < 1e-9)
    for weight, index in weights
    {
        let expected = cast(f64, weight) / 11.75
        Swag.require(Math.abs(table.sampledProbability(cast(u32, index)) - expected) < 1e-6)
        Swag.require(Math.abs(cast(f64, table.entries[index].probability) - expected) < 1e-6)
    }

    // A grid of draws lands on each index in proportion to its weight.
    var counts: [6] u32
    let steps = 600
    for i in steps
    {
        for j in steps
        {
            counts[table.sample((cast(f32, i) + 0.5) / steps, (cast(f32, j) + 0.5) / steps)] += 1
        }
    }

    Swag.require(counts[1] == 0)
    for weight, index in weights
    {
        let share = cast(f64, counts[index]) / cast(f64, steps * steps)
        Swag.require(Math.abs(share - cast(f64, weight) / 11.75) < 0.002)
    }
}

// A table of zero total weight chooses uniformly, and rebuilding reuses it.
#test
{
    var table: AliasTable
    let zeros: [4] f32 = [0, 0, 0, 0]
    table.build(zeros)
    for index in 4
    {
        Swag.require(Math.abs(table.sampledProbability(cast(u32, index)) - 0.25) < 1e-9)
    }

    let weights: [2] f32 = [1, 3]
    table.build(weights)
    Swag.require(table.entries.count == 2)
    Swag.require(Math.abs(table.sampledProbability(1) - 0.75) < 1e-6)
}

// The hierarchy covers every item once, in leaves no larger than the leaf size where it could
// split, and every node contains its children and its items.
#test
{
    var boxes: Array!{Bounds}
    for i in 200
    {
        let x = cast(f32, (i * 37) % 101)
        let y = cast(f32, (i * 53) % 89) * 0.5
        let z = cast(f32, i % 7)
        var box: Bounds
        box.add(Vector3{x, y, z})
        box.add(Vector3{x + 1, y + 0.5, z + 2})
        boxes.add(box)
    }

    var nodes: Array!{BvhNode}
    var order: Array!{u32}
    nodes.add(BvhNode{})     // Another hierarchy before this one.
    let root = buildBvh(boxes.toSlice(), 1000, ref nodes, ref order)
    Swag.require(root == 1)

    var seen: Array!{u32}
    seen.resize(200)
    var stack: Array!{u32}
    stack.add(root)
    while stack.count
    {
        let node = nodes[stack.popBack()]
        if node.count
        {
            for i in node.first until node.first + node.count
            {
                let item = order[i - 1000]
                seen[item] += 1
                let box = boxes[item]
                Swag.require(box.min.x >= node.lo.x and box.min.y >= node.lo.y and box.min.z >= node.lo.z)
                Swag.require(box.max.x <= node.hi.x and box.max.y <= node.hi.y and box.max.z <= node.hi.z)
            }

            continue
        }

        for child in node.first to node.first + 1
        {
            let inner = nodes[child]
            Swag.require(inner.lo.x >= node.lo.x and inner.lo.y >= node.lo.y and inner.lo.z >= node.lo.z)
            Swag.require(inner.hi.x <= node.hi.x and inner.hi.y <= node.hi.y and inner.hi.z <= node.hi.z)
            stack.add(child)
        }
    }

    for count in seen
    {
        Swag.require(count == 1)
    }
}

// The rows of a matrix for row vectors map points as the matrix does.
#test
{
    let transform         = Matrix4x4.createScale({2, 2, 2}).multiplied(Matrix4x4.createTranslation({1, 2, 3}))
    let rows              = affineRows(transform)
    let p                 = Vector3{0.5, -1, 4}
    let mapped            = transform.transformPoint(p)
    let expected: [3] f32 = [mapped.x, mapped.y, mapped.z]
    Swag.require(Math.abs(mapped.x - 2) < 1e-5 and Math.abs(mapped.z - 11) < 1e-5)
    for row in 3
    {
        let value = rows[row].x * p.x + rows[row].y * p.y + rows[row].z * p.z + rows[row].w
        Swag.require(Math.abs(value - expected[row]) < 1e-5)
    }
}

// Resampled importance sampling, as the emissive lighting pass runs it: candidates drawn from a
// source density, one kept with probability proportional to its target over its source, then
// weighted by W = sum / (M target). Over many trials the estimate f(y) W converges to the
// integral of f, even with a target that only resembles it; and merging two reservoirs weighted
// by their counts keeps it.
#test
{
    // Integrand on [0, 1): f(x) = 3 x^2, whose integral is one; target p(x) = x; source uniform.
    func f(x: f64)->f64      => 3 * x * x
    func target(x: f64)->f64 => x

    struct Reservoir
    {
        chosen: f64
        sum:    f64
        count:  f64
        target: f64
    }

    var random: Random.Generator
    random.seedU32(12345)

    func update(r: *Reservoir, x, weight, count, p: f64, u: f64)
    {
        r.sum   += weight
        r.count += count
        if weight > 0 and u * r.sum < weight
        {
            r.chosen = x
            r.target = p
        }
    }

    func weightOf(r: Reservoir)->f64 => r.target > 0 ? r.sum / (r.count * r.target) : 0

    func stream(random: *Random.Generator, candidates: u32)->Reservoir
    {
        var result: Reservoir
        for candidates
        {
            let x = random.nextF64()
            update(ref result, x, target(x), 1, target(x), random.nextF64())
        }

        return result
    }

    let trials = 200000
    var single, merged: f64
    for trials
    {
        let a = stream(ref random, 4)
        single += f(a.chosen) * weightOf(a)

        let b = stream(ref random, 8)
        var c: Reservoir
        update(ref c, a.chosen, target(a.chosen) * weightOf(a) * a.count, a.count, target(a.chosen), random.nextF64())
        update(ref c, b.chosen, target(b.chosen) * weightOf(b) * b.count, b.count, target(b.chosen), random.nextF64())
        merged += f(c.chosen) * weightOf(c)
    }

    Swag.require(Math.abs(single / trials - 1) < 0.01)
    Swag.require(Math.abs(merged / trials - 1) < 0.01)
}
