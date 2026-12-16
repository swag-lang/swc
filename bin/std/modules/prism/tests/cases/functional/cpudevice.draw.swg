#global private

using Core, Core.Math

// Returns the bytes of a float array.
func bytesOf(values: [..] const f32)->[..] const u8 => Swag.makeSlice(cast([*] const u8, values.buffer), cast(u64, values.count) * 4)

// Returns the bytes of a u32 array.
func bytesOfWords(values: [..] const u32)->[..] const u8 => Swag.makeSlice(cast([*] const u8, values.buffer), cast(u64, values.count) * 4)

const SolidVertex = """
                    layout(location = 0) in vec2 position;
                    layout(location = 1) in vec3 color;
                    layout(location = 0) out vec3 vertexColor;
                    void main() { gl_Position = vec4(position, 0.0, 1.0); vertexColor = color; }
                    """

const SolidFragment = """
                      layout(location = 0) in vec3 vertexColor;
                      layout(location = 0) out vec4 fragmentColor;
                      void main() { fragmentColor = vec4(vertexColor, 1.0); }
                      """

// Returns the RGBA bytes of pixel (`x`, `y`) of an image, `y` counted from the bottom row.
func pixelAt(image: *const Pixel.Image, x, y: u32)->[4] u8
{
    let at = (cast(u64, y) * cast(u64, image.width) + x) * 4
    return [image.pixels[at], image.pixels[at + 1], image.pixels[at + 2], image.pixels[at + 3]]
}

// A colored triangle covers half of a target, a flat color exactly.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    let attributes: [2] VertexAttribute = [VertexAttribute{0, .Float2, 0, 0}, VertexAttribute{1, .Float3, 0, 8}]
    let desc = PipelineDesc{shaders: {glslVertex: SolidVertex, glslFragment: SolidFragment}, attributes: attributes,
                            cullMode: .None, depthTest: false}
    let pipeline = expect gpu.createPipeline(desc)

    // The lower left half of the target, in clip space, in one flat color.
    let vertices: [15] f32 = [-1, -1, 1, 0.5, 0,   1, -1, 1, 0.5, 0,   -1, 1, 1, 0.5, 0]
    let buffer = expect gpu.createBuffer(BufferDesc{size: 60, usage: .Vertex}, bytesOf(vertices))
    let target = expect gpu.createTarget(TargetDesc{width: 8, height: 8})

    var list: CommandList
    list.beginPass(target, {0, 0, 1, 1})
    list.setPipeline(pipeline)
    list.setVertexBuffer(0, buffer, 20)
    list.draw(3)
    list.endPass()
    discard expect submitList(gpu, ref list)

    let image = expect gpu.readTarget(target)
    var covered = 0
    for y in 8
    {
        for x in 8
        {
            let pixel = pixelAt(image, x, y)
            if pixel[0] == 255 and pixel[1] == 128 and pixel[2] == 0
            {
                covered += 1
            }
            else
            {
                Swag.require(pixel[0] == 0 and pixel[1] == 0 and pixel[2] == 255)
            }
        }
    }

    // The diagonal pixels are covered when their centers are inside: 8 * 7 / 2 + 4.
    Swag.require(covered == 28 or covered == 32 or covered == 36)
    gpu.destroyTarget(target)
    gpu.destroyBuffer(buffer)
    gpu.destroyPipeline(pipeline)
}
