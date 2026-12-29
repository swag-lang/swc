#global namespace SoftGpu
#global #[Swag.StrictSafety]

using Swag, Core, Gpu.SoftGpu.Image

// A 4x4 cube whose face `f` holds `f + 1` everywhere.
private func makeCube()->Image.Texture
{
    var texture = expect Image.Texture.create({dimension: .Cube, width: 4, height: 4, format: .Rgba32Float})
    for face in 6
    {
        let value = cast(f32, face + 1)
        texture.clear(0, face, {value, value, value, 1})
    }

    return texture
}

private func look(texture: *const Image.Texture, sampler: *const Image.Sampler, x, y, z: f32)->f32
{
    let request: SampleRequest = {coord: {x, y, z}, lodMode: .Explicit}
    return Sampling.sample(texture, sampler, request).x
}

#test
{
    var cube = makeCube()
    let sampler: Image.Sampler = {}
    Swag.require(look(ref cube, ref sampler, 1, 0.2, -0.3) == 1)
    Swag.require(look(ref cube, ref sampler, -2, 0.2, 0.3) == 2)
    Swag.require(look(ref cube, ref sampler, 0.1, 5, 0.3) == 3)
    Swag.require(look(ref cube, ref sampler, 0.1, -5, 0.3) == 4)
    Swag.require(look(ref cube, ref sampler, 0.2, 0.3, 0.9) == 5)
    Swag.require(look(ref cube, ref sampler, 0.2, 0.3, -0.9) == 6)

    // Ties go to X, then Y, then Z.
    let nearest: Image.Sampler = {magFilter: .Nearest, minFilter: .Nearest, mipFilter: .None}
    Swag.require(look(ref cube, ref nearest, 1, 1, 1) == 1)
    Swag.require(look(ref cube, ref nearest, 0.5, 1, 1) == 3)
    Swag.require(look(ref cube, ref nearest, -1, -1, 1) == 2)
    Swag.require(look(ref cube, ref nearest, 0.5, 0.5, -1) == 6)
}

// The first row of a face is the one toward +Y on the side faces, and the texture coordinates
// of each face follow the Vulkan table.
#test
{
    var cube = expect Image.Texture.create({dimension: .Cube, width: 2, height: 2, format: .Rgba32Float})

    // Mark texel (1, 0) of the +X face, its top right corner as seen from outside.
    cube.storeFloat(1, 0, 0, 0, 0, 0, {9, 9, 9, 1})
    let nearest: Image.Sampler = {magFilter: .Nearest, minFilter: .Nearest, mipFilter: .None}

    // +X: s grows toward -Z, t grows toward -Y; texel (1, 0) is at -Z and +Y.
    Swag.require(look(ref cube, ref nearest, 1, 0.5, -0.5) == 9)
    Swag.require(look(ref cube, ref nearest, 1, 0.5, 0.5) == 0)
    Swag.require(look(ref cube, ref nearest, 1, -0.5, -0.5) == 0)
}

#test
{
    var cube = makeCube()
    let sampler: Image.Sampler = {mipFilter: .None}

    // Looking at the middle of a face leaves it untouched; at the seam with +Z the filter blends it
    // with the neighbour in equal parts: s = 0 puts the center of the footprint on the edge.
    Swag.require(look(ref cube, ref sampler, 1, 0, 0) == 1)
    Swag.require(look(ref cube, ref sampler, 1, 0, 1) == 3)

    // Corner: +X, +Y and +Z meet; the footprint straddles all three faces.
    // Texel taps: 1 at (0,0); 5 at the left; 3 at the top; the corner itself is (3 + 5) / 2 = 4.
    // top = (4 + 3) / 2, bottom = (5 + 1) / 2, the result (3.5 + 3) / 2.
    Swag.require(look(ref cube, ref sampler, 1, 1, 1) == 3.25)
}

private struct Step
{
    i: s32
    j: s32
}

// Crossing an edge and coming back lands on the same texel, on every edge of every face.
#test
{
    const Steps: [4] Step = [{-1, 0}, {1, 0}, {0, -1}, {0, 1}]
    for face in 6_u32
    {
        for size in [1_s32, 2, 4, 8]
        {
            for edgeI in size
            {
                for edgeJ in size
                {
                    for step in Steps
                    {
                        let outI = edgeI + step.i
                        let outJ = edgeJ + step.j
                        if outI >= 0 and outI < size and outJ >= 0 and outJ < size
                        {
                            continue
                        }

                        let across = cubeAcrossEdge(face, outI, outJ, size)
                        Swag.require(across.face != face)
                        Swag.require(across.i >= 0 and across.i < size and across.j >= 0 and across.j < size)

                        var returned = false
                        for back in Steps
                        {
                            let backI = across.i + back.i
                            let backJ = across.j + back.j
                            if backI >= 0 and backI < size and backJ >= 0 and backJ < size
                            {
                                continue
                            }

                            let home = cubeAcrossEdge(across.face, backI, backJ, size)
                            if home.face == face and home.i == edgeI and home.j == edgeJ
                            {
                                returned = true
                            }
                        }

                        Swag.require(returned)
                    }
                }
            }
        }
    }
}

#test
{
    // Left of the +X face is the right of +Z, with the same row; above +Y is the top of -Z, mirrored.
    for j in 4_s32
    {
        let side = cubeAcrossEdge(0, -1, j, 4)
        Swag.require(side.face == 4 and side.i == 3 and side.j == j)
    }

    for i in 4_s32
    {
        let top = cubeAcrossEdge(2, i, -1, 4)
        Swag.require(top.face == 5 and top.i == 3 - i and top.j == 0)
    }
}
