#global #[Swag.StrictSafety]
#global internal

using Core

// Declares what goes between a shader and the stages around it, and what the device tells of its invocation.
struct SpirvStage
{
    private
    {
        #[Swag.View]
        module:   maybe *const IrModule
        #[Swag.View]
        shader:   maybe *const IrShader
        #[Swag.View]
        words:    maybe *SpirvWords
        fields:   Array!{u32}     // Variable of each field in [[Compiler.IrDevice.fields]], or zero
        builtIns: [cast(u8, FirstDeviceEffect)] u32     // Variable of each function that reads one, or zero
        hasDepth: bool
    }
}

// Describes a variable that the device fills.
private struct BuiltIn
{
    call: IrDeviceCall
    name: SpvBuiltIn
    type: IrType     // `Void` for a truth value
}

private const BuiltIns = [
    BuiltIn{.GlobalInvocationId, .GlobalInvocationId, .I32x3},
    {.LocalInvocationId, .LocalInvocationId, .I32x3},
    {.LocalInvocationIndex, .LocalInvocationIndex, .I32},
    {.WorkgroupId, .WorkgroupId, .I32x3},
    {.WorkgroupCount, .NumWorkgroups, .I32x3},
    {.VertexIndex, .VertexIndex, .I32},
    {.InstanceIndex, .InstanceIndex, .I32},
    {.FragmentPosition, .FragCoord, .F32x4},
    {.IsFrontFacing, .FrontFacing, .Void},
    {.PrimitiveIndex, .PrimitiveId, .I32}]

impl SpirvStage
{
    mtd start(module: *const IrModule, shader: *const IrShader, words: *SpirvWords)
        where .module keeps module
        where .shader keeps shader
        where .words keeps words
        where ends .fields
    {
        .module   = module
        .shader   = shader
        .words    = words
        .hasDepth = false
        reset(ref .fields, module.device.fields.count, 0)
        for ref id in .builtIns
        {
            deref id = 0
        }
    }

    // Returns the variable of a field of the inputs or of the outputs, whose type is `type`.
    mtd fieldId(parameter: IrShaderParameter, member, type: u32)->u32
    {
        let index = parameter.first + member
        if .fields[index] != 0
        {
            return .fields[index]
        }

        let words    = unwrap .words
        let field    = .module!.device.fields[index]
        let isOutput = parameter.memory >= .Outputs
        let id       = words.newGlobal(isOutput ? .Output : .Input, type)
        .fields[index] = id
        if parameter.memory == .Triangles
        {
            words.decorate(id, .BuiltIn, [cast(u32, SpvBuiltIn.TriangleIndices)])
            return id
        }

        if hasLocation(field.role)
        {
            words.decorate(id, .Location, [field.location])
        }

        switch field.role
        {
        case .Position:
            words.decorate(id, .BuiltIn, [cast(u32, SpvBuiltIn.Position)])

        case .StrictPosition:
            words.decorate(id, .BuiltIn, [cast(u32, SpvBuiltIn.Position)])
            words.decorate(id, .Invariant)

        case .PointSize:
            words.decorate(id, .BuiltIn, [cast(u32, SpvBuiltIn.PointSize)])

        case .Depth:
            words.decorate(id, .BuiltIn, [cast(u32, SpvBuiltIn.FragDepth)])
            .hasDepth = true

        case .PerPrimitive:
            words.use(.MeshShading)
            words.decorate(id, .PerPrimitive)

        case .PrimitiveIndex:
            words.decorate(id, .BuiltIn, [cast(u32, SpvBuiltIn.PrimitiveId)])
            words.decorate(id, .PerPrimitive)

        // Only the stage that reads a value has to know how it changes.
        case .Linear, .Sample, .Flat where not isOutput and .shader!.stage == .Fragment:
            words.decorate(id, field.role == .Linear ? .NoPerspective : field.role == .Sample ? SpvDecoration.Sample : .Flat)
            if field.role == .Sample
            {
                words.use(.SampleRateShading)
            }

        default:
            break
        }

        return id
    }

    // Reads what a function of the device tells of the invocation. `types` has the types of the IR.
    mtd read(call: IrDeviceCall, types: *SpirvMemory)->u32
        where ends .words.code
        where ends types.failure
    {
        let words = unwrap .words
        for item in BuiltIns where item.call == call
        {
            let type  = item.type == .Void ? words.boolType() : types.typeOfIr(item.type)
            let input = ref .builtIns[cast(u8, call)]
            if deref input == 0
            {
                deref input = words.newGlobal(.Input, type)
                words.decorate(deref input, .BuiltIn, [cast(u32, item.name)])
                if call == .PrimitiveIndex
                {
                    words.use(.Geometry)
                    words.decorate(deref input, .Flat)
                }
            }

            return words.compute(.Load, type, [deref input])
        }

        types.refuse("a function of 'Swag.Shader' that it does not know")
        return words.uint(0)
    }

    // Tells whether the shader starts the workgroups of a mesh.
    mtd const isTask()->bool => .shader!.stage == .Task

    // Tells whether this stage has what a function of the device gives, or does what it does.
    mtd const has(call: IrDeviceCall)->bool
    {
        let stage = .shader!.stage
        switch call
        {
        case .GlobalInvocationId, .LocalInvocationId, .LocalInvocationIndex,
             .WorkgroupId, .WorkgroupCount, .ControlBarrier:
            return hasWorkgroups(stage)

        case .EmitTasks:     return stage == .Task
        case .SetMeshCounts: return stage == .Mesh
        case .VertexIndex, .InstanceIndex: return stage == .Vertex
        case .FragmentPosition, .IsFrontFacing, .PrimitiveIndex, .Discard, .Demote: return stage == .Fragment
        default:             return not isShared(call) or stage == .Fragment
        }
    }

    // Declares `function` as the entry point, once the variables that it uses are declared.
    mtd finish(function: u32)
    {
        let words  = unwrap .words
        let shader = unwrap .shader
        words.declareEntry(function, "main", modelOf(shader.stage))
        if shader.strictFloat32
        {
            words.use(.DenormPreserve)
            words.use(.SignedZeroInfNanPreserve)
            words.use(.RoundingModeRTE)
            words.execute(function, .DenormPreserve, [32])
            words.execute(function, .SignedZeroInfNanPreserve, [32])
            words.execute(function, .RoundingModeRTE, [32])
        }

        if hasWorkgroups(shader.stage)
        {
            words.execute(function, .LocalSize, shader.workgroup)
        }

        switch shader.stage
        {
        case .Task:
            words.use(.MeshShading)

        case .Mesh:
            words.use(.MeshShading)
            words.execute(function, .OutputVertices, [.countOf(.Vertices)])
            words.execute(function, .OutputPrimitives, [.countOf(.Triangles)])
            words.execute(function, .OutputTriangles)

        case .Fragment:
            words.execute(function, .OriginUpperLeft)
            if shader.testsEarly
            {
                words.execute(function, .EarlyFragmentTests)
            }

            if .hasDepth
            {
                words.execute(function, .DepthReplacing)
            }

        default:
            break
        }
    }
}

private impl SpirvStage
{
    // Returns the number of elements of what a mesh gives.
    mtd const countOf(memory: IrShaderMemory)->u32 => .module!.device.layouts[.shader!.layoutOf(memory)].count
}

private func modelOf(stage: IrStage)->SpvModel
{
    switch stage
    {
    case .Vertex:   return .Vertex
    case .Fragment: return .Fragment
    case .Task:     return .Task
    case .Mesh:     return .Mesh
    default:        return .GLCompute
    }
}
