#global private

using Core, Core.Math

// All candidate errors tie on a plane. Pin the collapse order across passes.
#[Swag.TestTag("stress")]
#test
{
    const Side = 400_u32
    var positions: Array!{Vector3}
    var indices:   Array!{u32}
    for y in 0 to Side
    {
        for x in 0 to Side
        {
            positions.add(Vector3{cast(f32, x), cast(f32, y), 0})
            if x < Side and y < Side
            {
                let a = y * (Side + 1) + x
                let c = a + Side + 1
                let quad: [6] u32 = [a, a + 1, c + 1, a, c + 1, c]
                indices.add(quad)
            }
        }
    }

    var mesh = MeshSimplifier.create(positions.toSlice(), indices.toSlice())
    var watch: Time.Stopwatch
    watch.start()
    Swag.require(mesh.reduce(indices.count / 4, 0))
    watch.stop()
    let triangles = mesh.triangles()
    let hash = Hash.xxHash64(cast([..] const u8, triangles))
    Swag.require(triangles.count == 240000 and hash == 5197364616499257773)
    Console.printf("flat grid in % us, % indices, hash %\n", watch.elapsedMicroseconds(), triangles.count, hash)
}
