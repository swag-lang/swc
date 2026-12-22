#global private

using Core, Core.Math

// Serves files from memory within a byte budget, as the directory of a document does, and counts
// how the importer reads them.
struct AheadSource
{
    files:      MemorySource
    budget:     u64
    used:       u64
    readCount:  u64
    aheadCount: u64
}

impl AheadSource
{
    mtd find(path: string)->Array!{u8} fail
    {
        for name, index in .files.names where deref name == path
        {
            return .files.files[index]
        }

        fail Usd.invalidError("USD file \"%\" is missing", path)
    }

    mtd count(size: u64) fail
    {
        if .used + size > .budget
        {
            fail Usd.limitError("USD input exceeds the limit of % bytes", .budget)
        }

        .used += size
    }
}

impl Usd.IAssetSource for AheadSource
{
    mtd impl read(path: string)->Array!{u8} fail
    {
        let bytes = try .find(path)
        try .count(bytes.count)
        .readCount += 1
        return bytes
    }
}

impl Usd.IReadAhead for AheadSource
{
    mtd impl readAhead(path: string)->Array!{u8} fail
    {
        let bytes = try .find(path)
        .aheadCount += 1
        return bytes
    }

    mtd impl useAhead(size: u64) fail => try .count(size)
}

const TextureCount = 40_u64

// Returns `TextureCount` textures, each of its own size and color, one damaged and one missing.
func textures()->MemorySource
{
    var result: #returntype
    for index in TextureCount where index != 6
    {
        let side = cast(s32, index % 13) + 1
        var pixels: Array!{u8}
        for texel in cast(u64, side * side)
        {
            pixels.add(cast(u8, index * 5))
            pixels.add(cast(u8, texel & 0xFF))
            pixels.add(200)
            pixels.add(index % 3 == 0 ? cast(u8, (100 + texel) & 0xFF) : 255)
        }

        let name = Format.toString("t%.png", index)
        result.addImage(name, side, side, .RGBA8, pixels.toSlice())
        if index == 14
        {
            result.files[result.files.count - 1].count = 40
        }
    }

    return result
}

// Returns a stage with one material per texture, those of an odd index bound to no prim. Every
// fourth one swaps the channels of its texture, which makes another image.
func stage()->Usd.Layer
{
    var text: String
    for index in TextureCount
    {
        text += Format.toString(#raw """
            def Material "M%"
            {
                token outputs:surface.connect = </M%/S.outputs:surface>
                def Shader "S"
                {
                    uniform token info:id = "UsdPreviewSurface"
                    color3f inputs:diffuseColor.connect = </M%/T.outputs:%>
                    token outputs:surface
                }
                def Shader "T"
                {
                    uniform token info:id = "UsdUVTexture"
                    asset inputs:file = @t%.png@
                    float3 outputs:rgb
                    float outputs:g
                }
            }
        """, index, index, index, index % 4 == 0 ? "g" : "rgb", index).toString()
        if index % 2 == 0
        {
            text += Format.toString("def Mesh \"P%\" { int[] faceVertexCounts = [3]\nint[] faceVertexIndices = [0, 1, 2]\npoint3f[] points = [(0, 0, 0), (1, 0, 0), (0, 1, 0)]\nuniform token subdivisionScheme = \"none\"\nrel material:binding = </M%> }\n", index, index).toString()
        }
    }

    return expect Usd.readText(String.join("#usda 1.0\n", text).toSlice(), "test.usda")
}

func requireSameScene(first, second: Scene)
{
    Swag.require(first.images.count == second.images.count and first.textures.count == second.textures.count)
    for ref image, index in first.images
    {
        Swag.require(image.width == second.images[index].width and image.pixelFormat == second.images[index].pixelFormat)
        Swag.require(image.pixels.toSlice() == second.images[index].pixels.toSlice())
    }

    for ref material, index in first.materials
    {
        Swag.require(material.name == second.materials[index].name and material.baseColor == second.materials[index].baseColor)
    }
}

// Textures read ahead give the scene that textures read on demand do, and only the used ones count
// in the budget: one byte less than they need fails the same texture.
#test
{
    let layer = stage()
    var plain = textures()
    var need  = 0_u64
    for name, index in plain.names
    {
        let number = expect StrConv.parseU64(name.toString()[1 until name.count - 4])
        need += number.value % 2 == 0 ? plain.files[index].count : 0
    }

    let expected = expect Usd.buildScene(layer, ref plain, {})
    Swag.require(expected.images.count > TextureCount / 4)

    var source = AheadSource{files: textures(), budget: need}
    requireSameScene(expect Usd.buildScene(layer, ref source, {}), expected)
    Swag.require(source.used == need)
    Swag.require(Swag.workerCount() < 2 or source.aheadCount > TextureCount / 2)

    var tight = AheadSource{files: textures(), budget: need - 1}
    let scene = expect Usd.buildScene(layer, ref tight, {})
    Swag.require(tight.used < need and scene.images.count == expected.images.count - 1)
}
