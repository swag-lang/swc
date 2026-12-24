#global internal
#global namespace Vulkan.Shader.Glsl

using Core

// Stages that have a variable, one bit per [[Stage]].
private
{
    const Vertices   = stageBit(.Vertex)
    const Control    = stageBit(.TessellationControl)
    const Evaluation = stageBit(.TessellationEvaluation)
    const Geometry   = stageBit(.Geometry)
    const Fragments  = stageBit(.Fragment)
    const Compute    = stageBit(.Compute)
    const Tasks      = stageBit(.Task)
    const Meshes     = stageBit(.Mesh)

    const Groups      = Compute | Tasks | Meshes
    const NotFragment = Vertices | Control | Evaluation | Geometry | Groups
}

// The length of an array that the shader or its layout sizes.
private const Unsized = Swag.U32.Max

private struct BuiltinVariable
{
    word:      Word
    stages:    u32
    builtIn:   SpvBuiltIn
    scalar:    Scalar
    rows:      u32
    length:    u32     // Zero when the variable is no array.
    isOutput:  bool
    flags:     MemberFlags
    extension: Extensions
    version:   u32     // The first one with the variable.
}

private const Variables: [?] BuiltinVariable = [
    {word: .V_gl_VertexIndex, stages: Vertices, builtIn: .VertexIndex, scalar: .Int, rows: 1},
    {word: .V_gl_InstanceIndex, stages: Vertices, builtIn: .InstanceIndex, scalar: .Int, rows: 1},
    {word: .V_gl_BaseVertex, stages: Vertices, builtIn: .BaseVertex, scalar: .Int, rows: 1, version: 460},
    {word: .V_gl_BaseInstance, stages: Vertices, builtIn: .BaseInstance, scalar: .Int, rows: 1, version: 460},
    {word: .V_gl_DrawID, stages: Vertices | Tasks | Meshes, builtIn: .DrawIndex, scalar: .Int, rows: 1, version: 460},
    {word: .V_gl_BaseVertexARB, stages: Vertices, builtIn: .BaseVertex, scalar: .Int, rows: 1, extension: .ShaderDrawParameters},
    {word: .V_gl_BaseInstanceARB, stages: Vertices, builtIn: .BaseInstance, scalar: .Int, rows: 1, extension: .ShaderDrawParameters},
    {word: .V_gl_DrawIDARB, stages: Vertices | Tasks | Meshes, builtIn: .DrawIndex, scalar: .Int, rows: 1, extension: .ShaderDrawParameters},
    {word: .V_gl_PatchVerticesIn, stages: Control | Evaluation, builtIn: .PatchVertices, scalar: .Int, rows: 1},
    {word: .V_gl_PrimitiveID, stages: Control | Evaluation, builtIn: .PrimitiveId, scalar: .Int, rows: 1},
    {word: .V_gl_PrimitiveID, stages: Fragments, builtIn: .PrimitiveId, scalar: .Int, rows: 1, flags: .Flat},
    {word: .V_gl_PrimitiveID, stages: Geometry, builtIn: .PrimitiveId, scalar: .Int, rows: 1, isOutput: true},
    {word: .V_gl_PrimitiveIDIn, stages: Geometry, builtIn: .PrimitiveId, scalar: .Int, rows: 1},
    {word: .V_gl_InvocationID, stages: Control | Geometry, builtIn: .InvocationId, scalar: .Int, rows: 1},
    {word: .V_gl_TessLevelOuter, stages: Control, builtIn: .TessLevelOuter, scalar: .Float, rows: 1, length: 4, isOutput: true, flags: .Patch},
    {word: .V_gl_TessLevelInner, stages: Control, builtIn: .TessLevelInner, scalar: .Float, rows: 1, length: 2, isOutput: true, flags: .Patch},
    {word: .V_gl_TessLevelOuter, stages: Evaluation, builtIn: .TessLevelOuter, scalar: .Float, rows: 1, length: 4, flags: .Patch},
    {word: .V_gl_TessLevelInner, stages: Evaluation, builtIn: .TessLevelInner, scalar: .Float, rows: 1, length: 2, flags: .Patch},
    {word: .V_gl_TessCoord, stages: Evaluation, builtIn: .TessCoord, scalar: .Float, rows: 3},
    {word: .V_gl_Layer, stages: Geometry, builtIn: .Layer, scalar: .Int, rows: 1, isOutput: true},
    {word: .V_gl_ViewportIndex, stages: Geometry, builtIn: .ViewportIndex, scalar: .Int, rows: 1, isOutput: true},
    {word: .V_gl_Layer, stages: Vertices | Control | Evaluation, builtIn: .Layer, scalar: .Int, rows: 1, isOutput: true, extension: .ViewportLayerArray},
    {word: .V_gl_ViewportIndex, stages: Vertices | Control | Evaluation, builtIn: .ViewportIndex, scalar: .Int, rows: 1, isOutput: true, extension: .ViewportLayerArray},
    {word: .V_gl_Layer, stages: Fragments, builtIn: .Layer, scalar: .Int, rows: 1, flags: .Flat},
    {word: .V_gl_ViewportIndex, stages: Fragments, builtIn: .ViewportIndex, scalar: .Int, rows: 1, flags: .Flat},
    {word: .V_gl_FragCoord, stages: Fragments, builtIn: .FragCoord, scalar: .Float, rows: 4},
    {word: .V_gl_FrontFacing, stages: Fragments, builtIn: .FrontFacing, scalar: .Bool, rows: 1},
    {word: .V_gl_PointCoord, stages: Fragments, builtIn: .PointCoord, scalar: .Float, rows: 2},
    {word: .V_gl_SampleID, stages: Fragments, builtIn: .SampleId, scalar: .Int, rows: 1, flags: .Flat},
    {word: .V_gl_SamplePosition, stages: Fragments, builtIn: .SamplePosition, scalar: .Float, rows: 2},
    {word: .V_gl_SampleMaskIn, stages: Fragments, builtIn: .SampleMask, scalar: .Int, rows: 1, length: Unsized, flags: .Flat},
    {word: .V_gl_SampleMask, stages: Fragments, builtIn: .SampleMask, scalar: .Int, rows: 1, length: Unsized, isOutput: true},
    {word: .V_gl_HelperInvocation, stages: Fragments, builtIn: .HelperInvocation, scalar: .Bool, rows: 1, flags: .Volatile},
    {word: .V_gl_FragDepth, stages: Fragments, builtIn: .FragDepth, scalar: .Float, rows: 1, isOutput: true},
    {word: .V_gl_ClipDistance, stages: Fragments, builtIn: .ClipDistance, scalar: .Float, rows: 1, length: Unsized},
    {word: .V_gl_CullDistance, stages: Fragments, builtIn: .CullDistance, scalar: .Float, rows: 1, length: Unsized},
    {word: .V_gl_ViewIndex, stages: Vertices | Control | Evaluation | Geometry | Meshes, builtIn: .ViewIndex, scalar: .Int, rows: 1, extension: .Multiview},
    {word: .V_gl_ViewIndex, stages: Fragments, builtIn: .ViewIndex, scalar: .Int, rows: 1, flags: .Flat, extension: .Multiview},
    {word: .V_gl_NumWorkGroups, stages: Groups, builtIn: .NumWorkgroups, scalar: .UInt, rows: 3},
    {word: .V_gl_WorkGroupID, stages: Groups, builtIn: .WorkgroupId, scalar: .UInt, rows: 3},
    {word: .V_gl_LocalInvocationID, stages: Groups, builtIn: .LocalInvocationId, scalar: .UInt, rows: 3},
    {word: .V_gl_GlobalInvocationID, stages: Groups, builtIn: .GlobalInvocationId, scalar: .UInt, rows: 3},
    {word: .V_gl_LocalInvocationIndex, stages: Groups, builtIn: .LocalInvocationIndex, scalar: .UInt, rows: 1},
    {word: .V_gl_NumSubgroups, stages: Groups, builtIn: .NumSubgroups, scalar: .UInt, rows: 1, extension: .SubgroupBasic},
    {word: .V_gl_SubgroupID, stages: Groups, builtIn: .SubgroupId, scalar: .UInt, rows: 1, extension: .SubgroupBasic},
    {word: .V_gl_SubgroupSize, stages: NotFragment, builtIn: .SubgroupSize, scalar: .UInt, rows: 1, extension: .SubgroupBasic},
    {word: .V_gl_SubgroupSize, stages: Fragments, builtIn: .SubgroupSize, scalar: .UInt, rows: 1, flags: .Flat, extension: .SubgroupBasic},
    {word: .V_gl_SubgroupInvocationID, stages: NotFragment, builtIn: .SubgroupLocalInvocationId, scalar: .UInt, rows: 1, extension: .SubgroupBasic},
    {word: .V_gl_SubgroupInvocationID, stages: Fragments, builtIn: .SubgroupLocalInvocationId, scalar: .UInt, rows: 1, flags: .Flat, extension: .SubgroupBasic},
    {word: .V_gl_SubgroupEqMask, stages: NotFragment, builtIn: .SubgroupEqMask, scalar: .UInt, rows: 4, extension: .SubgroupBallot},
    {word: .V_gl_SubgroupEqMask, stages: Fragments, builtIn: .SubgroupEqMask, scalar: .UInt, rows: 4, flags: .Flat, extension: .SubgroupBallot},
    {word: .V_gl_SubgroupGeMask, stages: NotFragment, builtIn: .SubgroupGeMask, scalar: .UInt, rows: 4, extension: .SubgroupBallot},
    {word: .V_gl_SubgroupGeMask, stages: Fragments, builtIn: .SubgroupGeMask, scalar: .UInt, rows: 4, flags: .Flat, extension: .SubgroupBallot},
    {word: .V_gl_SubgroupGtMask, stages: NotFragment, builtIn: .SubgroupGtMask, scalar: .UInt, rows: 4, extension: .SubgroupBallot},
    {word: .V_gl_SubgroupGtMask, stages: Fragments, builtIn: .SubgroupGtMask, scalar: .UInt, rows: 4, flags: .Flat, extension: .SubgroupBallot},
    {word: .V_gl_SubgroupLeMask, stages: NotFragment, builtIn: .SubgroupLeMask, scalar: .UInt, rows: 4, extension: .SubgroupBallot},
    {word: .V_gl_SubgroupLeMask, stages: Fragments, builtIn: .SubgroupLeMask, scalar: .UInt, rows: 4, flags: .Flat, extension: .SubgroupBallot},
    {word: .V_gl_SubgroupLtMask, stages: NotFragment, builtIn: .SubgroupLtMask, scalar: .UInt, rows: 4, extension: .SubgroupBallot},
    {word: .V_gl_SubgroupLtMask, stages: Fragments, builtIn: .SubgroupLtMask, scalar: .UInt, rows: 4, flags: .Flat, extension: .SubgroupBallot},
    {word: .V_gl_PrimitivePointIndicesEXT, stages: Meshes, builtIn: .PrimitivePointIndicesEXT, scalar: .UInt, rows: 1, length: Unsized, isOutput: true},
    {word: .V_gl_PrimitiveLineIndicesEXT, stages: Meshes, builtIn: .PrimitiveLineIndicesEXT, scalar: .UInt, rows: 2, length: Unsized, isOutput: true},
    {word: .V_gl_PrimitiveTriangleIndicesEXT, stages: Meshes, builtIn: .PrimitiveTriangleIndicesEXT, scalar: .UInt, rows: 3, length: Unsized, isOutput: true}]

#[Swag.ConstExpr]
private func stageBit(stage: Stage)->u32 => 1_u32 << cast(u32, stage)

// Declares the variables GLSL predefines for the stage of the shader, those that its text names.
func declareBuiltinVariables(unit: *Unit) fail
    where ends any Scope.entries
    where ends any ShaderModule.globals
    where ends any ShaderModule.types.types
{
    let stage = stageBit(unit.module.stage)
    let types = ref unit.module.types
    for ref variable in Variables where variable.stages & stage and unit.stream.uses(cast(u32, variable.word))
    {
        let isMissing = cast(u64, variable.extension) and not cast(u64, unit.stream.extensions & variable.extension)
        if isMissing or unit.stream.version < variable.version
        {
            continue
        }

        var type = TypeTable.vectorType(variable.scalar, variable.rows)
        if variable.length
        {
            type = variable.length == Unsized ? types.runtimeArray(type) : types.array(type, variable.length)
        }

        let id    = declareVariable(unit, variable.word, variable.isOutput ? .Output : .Input, type)
        let entry = unit.module.globalAt(id)
        entry.builtIn = cast(u32, variable.builtIn)
        entry.flags   = variable.flags
    }

    if stage & Groups and unit.stream.uses(cast(u32, Word.V_gl_WorkGroupSize))
    {
        // Its value waits for the layout of the shader.
        let name = cast(NameId, Word.V_gl_WorkGroupSize)
        unit.globals.add({kind: .Constant, access: .ReadOnly, name: name, type: TypeTable.vectorType(.UInt, 3)})
    }

    switch unit.module.stage
    {
    case .Vertex:
        declareMembers(unit)

    case .TessellationControl:
        declareVertices(unit, .V_gl_in, .Input)
        declareVertices(unit, .V_gl_out, .Output)

    case .TessellationEvaluation, .Geometry:
        declareVertices(unit, .V_gl_in, .Input)
        declareMembers(unit)

    case .Mesh:
        declareVertices(unit, .V_gl_MeshVerticesEXT, .Output)
        declarePrimitives(unit)

    default:
        break
    }
}

// Declares `word` and returns the variable.
private func declareVariable(unit: *Unit, word: Word, storage: SpvStorage, type: TypeId)->Ref
{
    let name = cast(NameId, word)
    let id   = unit.module.addVariable(name, storage, type)
    var access: AccessFlags
    if storage == .Input
    {
        access = .ReadOnly
    }

    unit.globals.add({kind: .Variable, storage: storage, access: access, name: name, type: type, id: id})
    return id
}

private func member(word: Word, type: TypeId, builtIn: SpvBuiltIn)->TypeMember
{
    return {name: cast(NameId, word), type: type, builtIn: cast(u32, builtIn)}
}

// Returns the members of `gl_PerVertex`.
private func vertexMembers(unit: *Unit)->[4] TypeMember
{
    let floats = unit.module.types.runtimeArray(TypeFloat)
    return [
        member(.V_gl_Position, TypeTable.vectorType(.Float, 4), .Position),
        member(.V_gl_PointSize, TypeFloat, .PointSize),
        member(.V_gl_ClipDistance, floats, .ClipDistance),
        member(.V_gl_CullDistance, floats, .CullDistance)]
}

// Declares the `gl_PerVertex` without a name that a stage writes. Its members stand for themselves.
private func declareMembers(unit: *Unit)
{
    const Block = cast(NameId, Word.V_gl_PerVertex)
    let members = vertexMembers(unit)
    var isUsed  = unit.stream.uses(Block)
    for each in members
    {
        isUsed = isUsed or unit.stream.uses(each.name)
    }

    if not isUsed
    {
        return
    }

    let id = unit.module.addVariable(0, .Output, unit.module.types.structType(Block, members, isBlock: true))
    unit.module.globalAt(id).isBlock = true
    for each, index in members
    {
        unit.globals.add({
            kind: .BlockMember,
            storage: .Output,
            name: each.name,
            type: each.type,
            id: id,
            index: cast(u32, index)})
    }
}

// Declares an array of `gl_PerVertex`, or of its peer in mesh shaders.
private func declareVertices(unit: *Unit, word: Word, storage: SpvStorage)
{
    if unit.stream.uses(cast(u32, word))
    {
        let block = word == .V_gl_MeshVerticesEXT ? Word.V_gl_MeshPerVertexEXT : .V_gl_PerVertex
        declareBlocks(unit, word, block, storage, vertexMembers(unit))
    }
}

// Declares what a mesh shader writes for each primitive.
private func declarePrimitives(unit: *Unit)
{
    if not unit.stream.uses(cast(u32, Word.V_gl_MeshPrimitivesEXT))
    {
        return
    }

    var members: [4] TypeMember = [
        member(.V_gl_PrimitiveID, TypeInt, .PrimitiveId),
        member(.V_gl_Layer, TypeInt, .Layer),
        member(.V_gl_ViewportIndex, TypeInt, .ViewportIndex),
        member(.V_gl_CullPrimitiveEXT, TypeBool, .CullPrimitiveEXT)]

    for ref each in members
    {
        each.flags = .PerPrimitive
    }

    declareBlocks(unit, .V_gl_MeshPrimitivesEXT, .V_gl_MeshPerPrimitiveEXT, .Output, members)
}

private func declareBlocks(unit: *Unit, word: Word, block: Word, storage: SpvStorage, members: [..] const TypeMember)
{
    let types = ref unit.module.types
    let type  = types.runtimeArray(types.structType(cast(NameId, block), members, isBlock: true))
    let id    = declareVariable(unit, word, storage, type)
    unit.module.globalAt(id).isBlock = true
}

// Checks that a mesh shader names no indices but those of the primitives its layout gives.
func checkPrimitiveIndices(unit: *Unit) fail
{
    const Indices: [?] struct { primitive, variable: Word } = [
        {.L_points,    .V_gl_PrimitivePointIndicesEXT},
        {.L_lines,     .V_gl_PrimitiveLineIndicesEXT},
        {.L_triangles, .V_gl_PrimitiveTriangleIndicesEXT}]

    let primitive = unit.module.layout.outputPrimitive
    for indices in Indices where indices.primitive != primitive and unit.stream.uses(cast(u32, indices.variable))
    {
        for token in unit.stream.tokens where token.kind == .Identifier and token.value == cast(u32, indices.variable)
        {
            let name = unit.stream.names.text(token.value)
            fail shaderError(unit.source, token.line, Format.toString("'%' : cannot be used (output primitive type mismatch)", name))
        }
    }
}
