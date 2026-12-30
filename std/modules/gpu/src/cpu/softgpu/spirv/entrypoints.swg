#global namespace SoftGpu.Spirv

using Swag, Core

// Entry points: their interface, the descriptors that they use and their execution modes.

// An entry point as declared, before the interface is resolved.
struct EntryDecl
{
    function:           u32
    name:               String
    stage:              Stage
    interfaceIds:       Array!{u32}
    localSize:          [3] u32
    localSizeIds:       [3] u32     // Constants that hold the workgroup size, zero when `localSize` does.
    depthReplacing:     bool
    earlyFragmentTests: bool
    originUpperLeft:    bool
    mesh:               MeshModes
}

impl Decoder
{
    // Declares an entry point.
    mtd declareEntryPoint(at, len: u32) fail
        where ends .entries
    {
        var decl: EntryDecl
        switch cast(SpvModel, .word(at, 1))
        {
        case SpvModel.Vertex:
            decl.stage = .Vertex

        case SpvModel.Fragment:
            decl.stage = .Fragment

        case SpvModel.GLCompute:
            decl.stage = .Compute

        case SpvModel.TaskEXT:
            decl.stage = .Task

        case SpvModel.MeshEXT:
            decl.stage = .Mesh

        case SpvModel.Geometry:

            // Its capability is accepted: it is also the one of a fragment shader that reads
            // `gl_PrimitiveID` or `gl_Layer`.
            fail reject("unsupported execution model Geometry (geometry shaders are not executed)")

        default:
            fail rejection(Format.toString("unsupported execution model %", .word(at, 1)))
        }

        decl.function  = .word(at, 2)
        decl.localSize = [1, 1, 1]
        let used = readInstructionString(.words, at + 3, at + len, ref decl.name)
        for i in at + 3 + used until at + len
        {
            decl.interfaceIds.add(.words[i])
        }

        .entries.add(#move decl)
    }

    // Records an execution mode of an entry point.
    mtd declareMode(entry: *EntryDecl, at: u32) fail
    {
        switch cast(SpvMode, .word(at, 2))
        {
        case SpvMode.LocalSize:
            entry.localSize = [.word(at, 3), .word(at, 4), .word(at, 5)]

        case SpvMode.OriginUpperLeft:
            entry.originUpperLeft = true

        case SpvMode.EarlyFragmentTests:
            entry.earlyFragmentTests = true

        case SpvMode.OutputVertices:
            entry.mesh.maxVertices = .word(at, 3)

        case SpvMode.OutputPrimitivesEXT:
            entry.mesh.maxPrimitives = .word(at, 3)

        case SpvMode.OutputPoints:
            entry.mesh.topology = .Points

        case SpvMode.OutputLinesEXT:
            entry.mesh.topology = .Lines

        case SpvMode.OutputTrianglesEXT:
            entry.mesh.topology = .Triangles

        case SpvMode.DepthReplacing, SpvMode.DepthGreater, SpvMode.DepthLess:
            entry.depthReplacing = true

        case SpvMode.DenormFlushToZero, SpvMode.RoundingModeRTZ:
            if .word(at, 3) != 32
            {
                fail reject("unsupported float control (16 and 64-bit floats keep subnormals and round to nearest even)")
            }

        default:
            break
        }
    }

    // Returns the number of interface locations that a value of `type` occupies.
    mtd locationCount(type: u32)->u32
    {
        let info = .typeOf(type)
        switch info.kind
        {
        case .Array, .Matrix:
            return info.count * .locationCount(info.elem)

        case .Vector:

            // Three or four components of 64 bits take two locations.
            return info.words > 4 ? 2 : 1

        case .Struct:
            var total = 0_u32
            for i in info.count
            {
                total += .locationCount(.mod.members[info.first + i].type)
            }

            return total

        default:
            return 1
        }
    }

    // Returns what the decorations of an interface variable, whose first word is `slot`, say of its leaves.
    mtd interfaceLeaf(id, slot: u32, output: bool)->InterfaceLeaf
    {
        var leaf: InterfaceLeaf
        leaf.output        = output
        leaf.slot          = slot
        leaf.location      = .decoValue(id, .Location)
        leaf.component     = .decoValue(id, .Component)
        leaf.builtIn       = .decoValue(id, .BuiltIn, NoValue)
        leaf.flat          = .hasDeco(id, .Flat)
        leaf.noPerspective = .hasDeco(id, .NoPerspective)
        leaf.centroid      = .hasDeco(id, .Centroid)
        leaf.perSample     = .hasDeco(id, .Sample)
        return leaf
    }

    // Adds the leaves of a part of an interface variable, one per scalar or vector. `part` describes the first one.
    mtd addLeaves(entry: *EntryPoint, type: u32, part: InterfaceLeaf)
        where ends entry.leaves
    {
        let info = .typeOf(type)
        if part.builtIn != NoValue or info.kind == .Vector or isComponent(info.kind)
        {
            .addLeaf(entry, type, part)
            return
        }

        var leaf = part
        switch info.kind
        {
        case .Array, .Matrix:
            for _ in info.count
            {
                .addLeaves(entry, info.elem, leaf)
                leaf.slot     += .typeOf(info.elem).words
                leaf.location += .locationCount(info.elem)
            }

        case .Struct:
            var next = part.location
            for i in info.count
            {
                let member = ref .mod.members[info.first + i]
                leaf.slot          = part.slot + member.wordOffset
                leaf.location      = member.location != NoValue ? member.location : next
                leaf.component     = member.component
                leaf.builtIn       = member.builtIn
                leaf.flat          = part.flat or member.flat
                leaf.noPerspective = part.noPerspective or member.noPerspective
                next               = leaf.location + .locationCount(member.type)
                .addLeaves(entry, member.type, leaf)
            }

        default:
            break
        }
    }

    // Adds the leaf of a scalar, of a vector or of a built-in, and records what the entry point uses.
    mtd addLeaf(entry: *EntryPoint, type: u32, part: InterfaceLeaf)
        where ends entry.leaves
    {
        let words  = .typeOf(type).words
        var leaf   = part
        var scalar = type
        if .typeOf(scalar).kind == .Array
        {
            scalar = .typeOf(scalar).elem
        }

        if .typeOf(scalar).kind == .Vector
        {
            scalar = .typeOf(scalar).elem
        }

        // A component of 64 bits is seen as its two words.
        leaf.kind  = .componentKind(scalar)
        leaf.kind  = leaf.kind == .Float and .typeOf(scalar).bits == 64 ? .Uint : leaf.kind
        leaf.words = words
        if leaf.builtIn != NoValue
        {
            leaf.location = NoValue
        }
        else if words > 4
        {
            // Three or four components of 64 bits go on in the next location.
            leaf.words = 4
            entry.leaves.add(leaf)
            leaf.words    = words - 4
            leaf.slot     += 4
            leaf.location += 1
        }

        entry.leaves.add(leaf)
        switch cast(SpvBuiltIn, leaf.builtIn)
        {
        case SpvBuiltIn.FragDepth:  entry.writesDepth = true
        case SpvBuiltIn.SampleMask: entry.usesSampleMask = entry.usesSampleMask or leaf.output
        default: break
        }

        if leaf.output
        {
            return
        }

        switch cast(SpvBuiltIn, leaf.builtIn)
        {
        case SpvBuiltIn.FragCoord:                           entry.readsFragCoord = true
        case SpvBuiltIn.FrontFacing:                         entry.readsFrontFacing = true
        case SpvBuiltIn.PointCoord:                          entry.readsPointCoord = true
        case SpvBuiltIn.PrimitiveId:                         entry.readsPrimitiveId = true
        case SpvBuiltIn.SampleId, SpvBuiltIn.SamplePosition: entry.readsSampleId = true
        case SpvBuiltIn.Layer, SpvBuiltIn.ViewportIndex:     entry.readsLayer = true
        default: break
        }
    }

    // Returns the component kind of a scalar type.
    mtd componentKind(scalar: u32)->ComponentKind
    {
        let info = .typeOf(scalar)
        switch info.kind
        {
        case .Float: return .Float
        case .Bool:  return .Bool
        case .Int:   return info.signed ? .Sint : .Uint
        default:     return .Float
        }
    }

    // Describes the resource variable `index` of the module as a public descriptor binding.
    mtd describeResource(index: u32)->DescriptorBinding
    {
        let res = ref .mod.resources[index]
        var result: DescriptorBinding
        result.set      = res.set
        result.binding  = res.binding
        result.count    = 1
        result.writable = res.writable
        if res.arrayed
        {
            let variable = .ids[res.id]
            let outer    = .typeOf(.typeOf(variable.type).elem)
            result.count = outer.kind == .RuntimeArray ? 0 : outer.count
        }

        let inner = .typeOf(res.type)
        switch res.kind
        {
        case .Buffer:
            result.kind = res.storage == .Uniform ? DescriptorKind.UniformBuffer : DescriptorKind.StorageBuffer

        case .Sampler:
            result.kind = .Sampler

        case .Image, .SampledImage:
            var image = inner
            if res.kind == .SampledImage
            {
                image = .typeOf(inner.elem)
            }

            result.kind = res.kind == .SampledImage ? DescriptorKind.CombinedImageSampler :
                          (image.imageSampled == 2 ? DescriptorKind.StorageImage : DescriptorKind.SampledImage)
            switch image.imageDim
            {
            case 0:  result.dimension = .Dim1D
            case 1:  result.dimension = .Dim2D
            case 2:  result.dimension = .Dim3D
            case 3:  result.dimension = .Cube
            case 4:  result.dimension = .Rect
            case 5:  result.dimension = .Buffer
            default: result.dimension = .SubpassData
            }

            result.arrayed      = image.imageArrayed != 0
            result.multisampled = image.imageMs != 0
            result.depth        = image.imageDepth == 1
            if image.sampledType != NoValue
            {
                result.sampledKind = .componentKind(image.sampledType)
            }

        case .AccelerationStructure:
            result.kind     = .AccelerationStructure
            result.writable = false

        default:
            break
        }

        return result
    }

    // Builds the entry points of the module.
    mtd resolveEntryPoints() fail
    {
        for decl in .entries
        {
            var entry: EntryPoint
            entry.name               = decl.name
            entry.stage              = decl.stage
            entry.localSize          = .localSizeOf(decl)
            entry.depthReplacing     = decl.depthReplacing
            entry.earlyFragmentTests = decl.earlyFragmentTests
            entry.originUpperLeft    = decl.originUpperLeft
            entry.function           = .ids[decl.function].index
            entry.discards           = .usesDiscard
            entry.meshTopology       = decl.mesh.topology
            entry.maxVertices        = decl.mesh.maxVertices
            entry.maxPrimitives      = decl.mesh.maxPrimitives
            var seenResources = false
            for id in decl.interfaceIds
            {
                let variable = ref .ids[id]
                if variable.kind != .Value or .typeOf(variable.type).kind != .Pointer
                {
                    continue
                }

                if variable.descVar != NoValue
                {
                    entry.descriptors.add(.describeResource(variable.descVar))
                    seenResources = true
                    continue
                }

                if try .addMeshInterface(ref entry, id)
                {
                    continue
                }

                let storage = .typeOf(variable.type).storage
                if storage != .Output and storage != .Input
                {
                    continue
                }

                let firstLeaf = entry.leaves.count
                .addLeaves(ref entry, .typeOf(variable.type).elem, .interfaceLeaf(id, variable.ptrW1, storage == .Output))
                .markPerPrimitive(ref entry, id, firstLeaf)
            }

            if not seenResources and .words[1] < 0x10400
            {
                // Before SPIR-V 1.4 the interface of an entry point lists no resources: every one is used.
                for index in .mod.resources.count
                {
                    entry.descriptors.add(.describeResource(cast(u32, index)))
                }
            }

            for ref leaf in entry.leaves where leaf.builtIn == NoValue and leaf.location != NoValue
            {
                var variable: InterfaceVariable
                variable.location      = leaf.location
                variable.component     = leaf.component
                variable.components    = leaf.words
                variable.kind          = leaf.kind
                variable.flat          = leaf.flat
                variable.noPerspective = leaf.noPerspective
                variable.centroid      = leaf.centroid
                variable.perSample     = leaf.perSample
                variable.perPrimitive  = leaf.perPrimitive
                if leaf.output
                {
                    entry.outputs.add(variable)
                }
                else
                {
                    entry.inputs.add(variable)
                }
            }

            let byLocation = func|| (a: InterfaceVariable, b: InterfaceVariable)->s32
            {
                if a.location != b.location
                {
                    return a.location < b.location ? -1 : 1
                }

                return a.component < b.component ? -1 : (a.component > b.component ? 1 : 0)
            }

            entry.inputs.sort(byLocation)
            entry.outputs.sort(byLocation)

            .mod.entryPoints.add(#move entry)
        }
    }
}
