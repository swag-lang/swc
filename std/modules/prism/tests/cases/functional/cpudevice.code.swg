#global private

using Core, Core.Math

// Opens a CPU device that compiles nothing and finds nothing in a tier.
func openWithoutCompiler(cache: string)->*CpuDevice
{
    let result = expect Prism.openCpuDevice({cacheDirectory: cache, bakedShaders: cache, compileShaders: false, checkShaders: testShaderChecks(), meshShaders: true})
    Swag.require(not shadersOf(result).canCompile())
    return result
}

// Requires that `error` is about a parameter and has `text` in its message.
func requireMessage(error: Swag.Error, text: string)
{
    Swag.require(failed(error))
    Swag.require(error.value() is Errors.BadParameterError and Utf8.contains(Errors.message(error.value()), text), Errors.message(error.value()))
}

// The functions of the program are the stages of compute, graphics and mesh pipelines on a device that has no
// compiler and an empty tier. Neither counts a shader looked up.
#test
{
    let device = openWithoutCompiler(testShaderDirectory())
    defer closeCpuTestDevice(device)
    requireCodeCompute(device)
    requireTinted(device, tintDesc({vertex: Swag.shaderOf(coverTinted), fragment: Swag.shaderOf(paintTinted)}))
    requireTinted(device, tintDesc({task: Swag.shaderOf(launchTinted), mesh: Swag.shaderOf(meshTinted), fragment: Swag.shaderOf(paintTinted)}), isMesh: true)
    Swag.require(device.stats().shaderCompiles == 0 and device.stats().shadersFound == 0)
}

// A function and a text go together in a pipeline.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    var desc = tintDesc({vertex: CoverScreenSwag, fragment: Swag.shaderOf(paintPushed), name: "test.mixed"})
    requireTinted(gpu, desc)
    desc.shaders = {vertex: Swag.shaderOf(coverTinted), fragment: PaintSwag, name: "test.mixed"}
    desc.pushConstantBytes = #sizeof(Vector4)
    requireTinted(gpu, desc)
}

#[Swag.Shader.Fragment]
func paintPushed(push: TintPush)->Shading.F32x4 => push.color

// A function for another stage, too few push constants, and a record without its words are refused with the name
// of the function or of the pipeline.
#test
{
    let device = expect openCpuTestDevice()
    defer closeCpuTestDevice(device)
    let gpu: IDevice = device

    var error: Swag.Error
    discard catch gpu.createComputePipeline({shaders: {compute: Swag.shaderOf(paintTinted), name: "test.wrong"}}) into error
    requireMessage(error, "shader 'test.wrong': the function 'Prism.paintTinted' is a fragment shader, given as the compute stage")

    discard catch gpu.createPipeline(tintDesc({vertex: Swag.shaderOf(coverTinted), fragment: Swag.shaderOf(fillPlaces)})) into error
    requireMessage(error, "shader 'Prism.coverTinted': the function 'Prism.fillPlaces' is a compute shader, given as the fragment stage")

    var desc = tintDesc({vertex: Swag.shaderOf(coverTinted), fragment: Swag.shaderOf(paintTinted)})
    desc.pushConstantBytes = 12
    discard catch gpu.createPipeline(desc) into error
    requireMessage(error, "shader 'Prism.coverTinted': the pipeline states 12 bytes of push constants, and its stages read 16")

    discard catch gpu.createComputePipeline({shaders: {compute: Swag.shaderOf(fillPlaces)}, pushConstantBytes: 8}) into error
    requireMessage(error, "states 8 bytes of push constants, and its stages read 16")

    let empty = Swag.ShaderCode{name: "nothing", words: []}
    discard catch gpu.createComputePipeline({shaders: {compute: ref empty}}) into error
    requireMessage(error, "'nothing' has no SPIR-V")

    discard catch gpu.createComputePipeline({}) into error
    Swag.require(failed(error))
}

// The size of a dispatch in invocations gives the workgroups that cover it.
#test
{
    let fill = Swag.shaderOf(fillPlaces)
    var list: CommandList
    list.dispatchInvocations(fill, 16, 8)
    list.dispatchInvocations(fill, 17, 9, 3)
    list.dispatchInvocations(fill, 0)
    list.dispatchInvocations(fill, Swag.U32.Max)
    let commands = list.commands.toSlice()
    Swag.require(commands[0].groups == [2, 2, 1])
    Swag.require(commands[1].groups == [3, 3, 3])
    Swag.require(commands[2].groups == [0, 1, 1])
    Swag.require(commands[3].groups == [1_u32 << 29, 1, 1])
}

// The key of prepared stages follows the content of their code, not its address.
#test
{
    let fill = Swag.shaderOf(fillPlaces)
    var words: Array!{u32}
    words.add(fill.words)
    let copy = Swag.ShaderCode{name: fill.name, words: words.toSlice(), stage: fill.stage, workgroup: fill.workgroup, constantSize: fill.constantSize}
    let key  = VulkanDevice.preparedKey(fill, {}, "places")
    Swag.require(key == VulkanDevice.preparedKey(ref copy, {}, "places"))
    Swag.require(key != VulkanDevice.preparedKey(Swag.shaderOf(fillScaled!{3}), {}, "places"))
}
