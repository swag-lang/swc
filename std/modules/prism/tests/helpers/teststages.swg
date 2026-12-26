#global internal

using Core

// Returns the text of a stage that a test brings: the function `entry` of `source`, for the bits of its generic arguments.
//
// The source is in the namespace `Shading`, after the common file, the one that covers the screen and `files`. Call it through `#run`.
func testStage(entry, source: string, arguments: [..] const u64 = [], files: [..] const string = [])->string
{
    let file = String.join("#global internal\n#global namespace Shading\n", source)
    var texts: Array!{string}
    texts.add(SwagCommon)
    texts.add(SwagFullScreen)
    texts.add(files)
    texts.add(swagFile("test.swg", file.toSlice()))
    return kept(swagStage(entry, texts.toSlice(), arguments))
}

// The push constants of a test stage that traces the scene of a renderer: `RowPush` and `NormalPush` in their texts.
struct TestTracePush
{
    scene:  Shading.TraceScene
    tables: Shading.U32x4
    params: Shading.U32x4
}

// Returns the text of a stage `entry` that goes on with the last one of `files`, so that a test reaches what this file keeps for itself.
//
// Call it through `#run`.
func stageOver(entry: string, files: [..] const string, source: string)->string
{
    var result = swagStage(entry, files)
    result += source
    return kept(result)
}

// Places a corner that a buffer holds in clip space, and paints the color of the push constants.
const PlaceSwag = #run testStage("placeCorner", """
    struct FlatCorner
    {
        position: F32x2
    }

    #[Swag.Shader(.Vertex)]
    func placeCorner(#[Swag.StageInput] corner: FlatCorner)->ScreenVertex => {[corner.position.x, corner.position.y, 0, 1]}
    """)
const PaintSwag = #run testStage("paintColor", """
    struct PaintPush
    {
        color: F32x4
    }

    #[Swag.Shader(.Fragment)]
    func paintColor(push: PaintPush)->F32x4 => push.color
    """)

// Shows a texture as it is, texel by texel, for a test that reads a color or a depth.
struct ShowPush
{
    image:     u32
    isInteger: u32
}

const ShowSwag = #run testStage("showImage", """
    struct ShowPush
    {
        image:     u32
        isInteger: u32
    }

    #[Swag.Shader(.Fragment)]
    func showImage(push: ShowPush)->F32x4
    {
        let at = cast(S32x2, Swag.Gpu.fragmentPosition().xy)
        return push.isInteger != 0 ? cast(F32x4, Swag.Gpu.fetch(Swag.Gpu.texture2DInteger(TableSet, TextureTable, push.image), at, 0)) : fetchTexel(push.image, at)
    }
    """)

// Returns the texels of `image` as four floats each, on a device that reads the texels of its targets.
func readImage(device: *CpuDevice, image: Descriptor, width, height: u32, isInteger: bool = false)->Array!{u8}
{
    let gpu:      IDevice = device
    let readback: ITargetTexelReadback = device
    let shown = expect gpu.createTarget({width: width, height: height, format: .Rgba32Float})
    var list:     CommandList
    list.beginPass(shown, {})
    list.setPipeline(expect gpu.createPipeline({shaders: {CoverScreenSwag, ShowSwag, name: "test.show"},
                                                cullMode: .None,
                                                depthTest: false,
                                                attachments: {color: .Rgba32Float, samples: 1},
                                                pushConstantBytes: #sizeof(ShowPush)}))
    list.setPushConstants(ShowPush{image.index, isInteger ? 1 : 0})
    list.draw(3)
    list.endPass()
    discard expect submitList(gpu, ref list)
    return expect readback.readTargetTexels(shown)
}
