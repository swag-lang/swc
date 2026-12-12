#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Math

// World cells use floor so negative coordinates stay in the same half-meter partition as GLSL.
#test
{
    Swag.require(RadianceCacheCell.at({0.49, 0, -0.01}) == [0, 0, -1])
    Swag.require(RadianceCacheCell.at({0.5, 1, -0.5}) == [1, 2, -1])
    Swag.require(RadianceCacheCell.hash([-4, 3, 9]) == RadianceCacheCell.hash([-4, 3, 9]))
    Swag.require(RadianceCacheCell.hash([-4, 3, 9]) != RadianceCacheCell.hash([-4, 3, 10]))
}

// Linear probing keeps colliding world cells distinct, and updates retain their running mean.
#test
{
    let first = [0, 0, 0]
    var second: [3] s32
    for candidate in 1 until 128
    {
        let cell: [3] s32 = [cast(s32, candidate), 0, 0]
        if (RadianceCacheCell.hash(cell) & 1) == (RadianceCacheCell.hash(first) & 1)
        {
            second = cell
            break
        }
    }

    Swag.require(second != first)
    var cache: RadianceCacheModel
    cache.init(2)
    Swag.require(cache.update(first, {1, 2, 3}))
    Swag.require(cache.update(second, {4, 5, 6}))
    Swag.require(cache.update(first, {3, 4, 5}))

    var found: Vector3
    Swag.require(cache.lookup(first, ref found))
    Swag.require(found.isEqualEpsilon({2, 3, 4}, 1e-6))
    Swag.require(cache.lookup(second, ref found))
    Swag.require(found == Vector3{4, 5, 6})
    Swag.require(not cache.lookup([20, 20, 20], ref found))
    Swag.require(not cache.update([20, 20, 20], {1, 1, 1}))
}

// Saturation halves the retained sample count before accepting a new sample.
#test
{
    var cache: RadianceCacheModel
    cache.init(2)
    let cell = [3, -2, 1]
    for 4096
    {
        Swag.require(cache.update(cell, {2, 2, 2}))
    }

    Swag.require(cache.update(cell, {4, 4, 4}))
    var found: Vector3
    Swag.require(cache.lookup(cell, ref found))
    Swag.require(found.isEqualEpsilon({2 + 2.0 / 2049, 2 + 2.0 / 2049, 2 + 2.0 / 2049}, 1e-5))
}

// The CPU model follows the shader's fixed-point quantization and radiance clamp.
#test
{
    var cache: RadianceCacheModel
    cache.init(2)
    let cell = [-1, 2, 3]
    Swag.require(cache.update(cell, {0.001, 64, 70}))

    var found: Vector3
    Swag.require(cache.lookup(cell, ref found))
    Swag.require(found == Vector3{0, 64, 64})

    Swag.require(cache.update(cell, {0.01, 0, 0}))
    Swag.require(cache.lookup(cell, ref found))
    Swag.require(found.isEqualEpsilon({3.0 / 512, 32, 32}, 1e-6))
}
