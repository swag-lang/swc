#global private

using Core, Core.Math.Simd

struct VertexOut
{
    #[Swag.Shader.Position]
    position: F32x4

    #[Swag.Shader.Smooth(3)]
    coordinate: F32x2

    #[Swag.Shader.Flat(6)]
    sprite: u32
}

#[Swag.Shader.Vertex]
func vertex()->VertexOut
{
    return {position: [0, 0, 0, 1], coordinate: [0.2, 0.1], sprite: 2}
}

struct FragmentIn
{
    #[Swag.Shader.Linear(3)]
    renamed: F32x2
}

#[Swag.Shader.Fragment]
func fragment(#[Swag.Shader.StageInput] input: FragmentIn)->F32x4
{
    return [input.renamed, 0, 1]
}

struct WrongShape
{
    #[Swag.Shader.Smooth(3)]
    coordinate: F32x3
}

#[Swag.Shader.Fragment]
func wrongShape(#[Swag.Shader.StageInput] input: WrongShape)->F32x4
{
    return [input.coordinate, 1]
}

struct WrongLocation
{
    #[Swag.Shader.Smooth(4)]
    coordinate: F32x2
}

#[Swag.Shader.Fragment]
func wrongLocation(#[Swag.Shader.StageInput] input: WrongLocation)->F32x4
{
    return [input.coordinate, 0, 1]
}

#test
{
    let vs = Swag.Shader.of(vertex)
    let fs = Swag.Shader.of(fragment)
    Swag.require(vs.hasVaryingInfo and fs.hasVaryingInfo)
    Swag.require(vs.outputs.count == 2 and fs.inputs.count == 1)
    Swag.require(fs.inputs[0].location == 3 and fs.inputs[0].width == 32 and fs.inputs[0].lanes == 2)
    Swag.require(fs.inputs[0].kind == .Float and fs.inputs[0].interpolation == .Linear)
    Swag.require(vs.outputs[1].kind == .Integer and vs.outputs[1].interpolation == .Flat)

    let valid = PipelineDesc{shaders: {vertex: vs, fragment: fs}}
    discard expect valid.resolved()

    let incompatible = PipelineDesc{shaders: {name: "varying test", vertex: vs, fragment: Swag.Shader.of(wrongShape)}}
    requireError(try incompatible.resolved(), Errors.BadParameterError, "Pipeline 'varying test' has incompatible vertex and fragment values at location 3")
    let missing = PipelineDesc{shaders: {name: "varying test", vertex: vs, fragment: Swag.Shader.of(wrongLocation)}}
    requireError(try missing.resolved(), Errors.BadParameterError, "Pipeline 'varying test' has no vertex output for fragment location 4")

    // A code record supplied at runtime may lack reflected varyings. In that case the backend
    // remains responsible for validating the module.
    var dynamic = deref Swag.Shader.of(wrongShape)
    dynamic.hasVaryingInfo = false
    let unreflected = PipelineDesc{shaders: {vertex: vs, fragment: ref dynamic}}
    discard expect unreflected.resolved()
}
