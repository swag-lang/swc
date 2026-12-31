#global #[Swag.StrictSafety]
#global private

using Core

private struct LivePush
{
    value: f32
    cells: u32
}

private struct LiveCell { value: f32, }

#[Swag.Shader.Compute(8, 4)]
private func fillLive!{Scale: u32}(push: LivePush)
{
    Swag.Shader.buffer!{LiveCell}(0, 2, push.cells)[Swag.Shader.globalInvocationId().x].value = push.value * Scale
}

private struct RenamedLivePush
{
    value: f32
    cells: u32
}

private struct ReorderedLivePush
{
    cells: u32
    value: f32
}

#[Swag.Shader.Compute]
private func compatibleLive(_: RenamedLivePush) {}

#[Swag.Shader.Compute]
private func incompatibleLive(_: ReorderedLivePush) {}

private func lineOf(shader: *const Swag.ShaderCode, stage, constants: u32, structures: [..] const u64, layout: u64 = 0)->String
{
    var numbers: String
    for structure, i in structures
    {
        numbers.append(i ? "," : "")
        numbers.append(Format.toString("%", structure))
    }

    let root = layout == 0 ? shader.constantLayout : layout
    return Format.toString("[swag.shader] stage=% workgroup=2,3,4 constants=% specialization=0 structures=% constantlayout=% specializationlayout=0 name=%",
                           stage, constants, numbers, root, shader.name)
}

// The canvas reads the line that the compiler writes about a shader, and accepts the shader while the program gives it the same values.
#test
{
    let shader = Swag.shaderOf(fillLive!{3})
    Swag.require(shader.arguments.count == 1 and shader.arguments[0] == 3)
    Swag.require(shader.structures.count == 2)

    var next: Canvas.LiveDescription
    let same = lineOf(shader, 0, shader.constantSize, shader.structures)
    Swag.require(Canvas.readDescription(same, shader.name, ref next))
    Swag.require(next.workgroup[0] == 2 and next.workgroup[1] == 3 and next.workgroup[2] == 4)
    Swag.require(next.structures.count == 2 and next.structures[1] == shader.structures[1])
    Swag.require(Canvas.fitsProgram(shader, ref next))
    Swag.require(not Canvas.readDescription(same, "fillLive", ref next))
    Swag.require(not Canvas.readDescription("sema ok: 3 files", shader.name, ref next))

    // A buffer that the shader does not read any more, or a new one, changes nothing for the program.
    Swag.require(Canvas.readDescription(lineOf(shader, 0, shader.constantSize, [shader.structures[0], 7_u64 << 32]), shader.name, ref next))
    Swag.require(Canvas.fitsProgram(shader, ref next))

    // A rename keeps the root compatible only when the ordered fields still match.
    let compatible   = Swag.shaderOf(compatibleLive)
    let incompatible = Swag.shaderOf(incompatibleLive)
    Swag.require(shader.constantLayout != 0)
    Swag.require(shader.constantSize == compatible.constantSize and shader.constantSize == incompatible.constantSize)
    Swag.require(shader.constantLayout == compatible.constantLayout and shader.constantLayout != incompatible.constantLayout)
    Swag.require(Canvas.readDescription(lineOf(shader, 0, compatible.constantSize, compatible.structures, compatible.constantLayout), shader.name, ref next))
    Swag.require(Canvas.fitsProgram(shader, ref next))
    Swag.require(Canvas.readDescription(lineOf(shader, 0, incompatible.constantSize, incompatible.structures, incompatible.constantLayout), shader.name, ref next))
    Swag.require(not Canvas.fitsProgram(shader, ref next))

    // Another layout, another size or another stage needs another program.
    for line in [lineOf(shader, 0, shader.constantSize, [shader.structures[0], shader.structures[1] ^ 1]),
                 lineOf(shader, 0, shader.constantSize + 4, shader.structures),
                 lineOf(shader, 2, shader.constantSize, shader.structures)]
    {
        Swag.require(Canvas.readDescription(line.toString(), shader.name, ref next))
        Swag.require(not Canvas.fitsProgram(shader, ref next))
    }
}

// The view shows the errors of the script without its folder, and without the lines about the command.
#test
{
    let output = "/home/me/work/a.swgs:3:1-2: error[x]: wrong\n    let a\nsema error: 3 files\ncommand error: sema a.swgs, 1 error\n"
    Swag.require(Canvas.messagesOf(output, "/home/me/work/a.swgs") == "a.swgs:3:1-2: error[x]: wrong\n    let a")
}

// A replacement keeps the fresh locations and shapes reported by the compiler.
#test
{
    var next: Canvas.LiveDescription
    const Line = "[swag.shader] stage=2 workgroup=1,1,1 constants=0 specialization=0 inputs=3,16777760 outputs=0,1056 name=outline"
    Swag.require(Canvas.readDescription(Line, "outline", ref next))
    Swag.require(next.hasVaryingInfo and next.inputs.count == 1 and next.outputs.count == 1)
    Swag.require(next.inputs[0].location == 3 and next.inputs[0].width == 32 and next.inputs[0].lanes == 2)
    Swag.require(next.inputs[0].kind == .Float and next.inputs[0].interpolation == .Linear)
    Swag.require(next.outputs[0].location == 0 and next.outputs[0].lanes == 4)

    const Malformed = "[swag.shader] stage=2 constants=0 inputs=3,abc outputs= name=outline"
    Swag.require(Canvas.readDescription(Malformed, "outline", ref next))
    Swag.require(not next.hasVaryingInfo)
}
