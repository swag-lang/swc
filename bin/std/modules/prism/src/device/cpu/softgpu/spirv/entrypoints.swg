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
    // Returns the number of interface locations that a value of `type` occupies.
    mtd locationCount(type: u32)->u32
    {
        let info = .typeOf(type)
        switch info.kind
        {
        case .Array:
            return info.count * .locationCount(info.elem)

        case .Matrix:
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

    // Adds the leaves of an interface variable, one per scalar or vector.
    mtd addLeaves(entry: *EntryPoint, type, slot: u32, output: bool, location, component, builtIn: u32, flat, noPerspective, centroid, perSample: bool)
    {
        let info = .typeOf(type)
        if builtIn != NoValue or
           info.kind == .Bool or
           info.kind == .Int or
           info.kind == .Float or
           info.kind == .Vector
        {
            var leaf: InterfaceLeaf
            leaf.output        = output
            leaf.slot          = slot
            leaf.words         = info.words
            leaf.location      = builtIn != NoValue ? NoValue : location
            leaf.component     = component
            leaf.builtIn       = builtIn
            leaf.flat          = flat
            leaf.noPerspective = noPerspective
            leaf.centroid      = centroid
            leaf.perSample     = perSample
            var scalar = type
            if info.kind == .Vector or info.kind == .Array
            {
                scalar = info.elem
            }

            if .typeOf(scalar).kind == .Vector
            {
                scalar = .typeOf(scalar).elem
            }

            leaf.kind = .componentKind(scalar)
            if .typeOf(scalar).bits == 64 and leaf.kind == .Float
            {
                // The words of the components, two for each.
                leaf.kind = .Uint
            }

            if builtIn == NoValue and info.words > 4
            {
                var rest = leaf
                leaf.words    = 4
                rest.words    = info.words - 4
                rest.slot     += 4
                rest.location += 1
                entry.leaves.add(leaf)
                entry.leaves.add(rest)
            }
            else
            {
                entry.leaves.add(leaf)
            }

            if builtIn == cast(u32, SpvBuiltIn.FragDepth)
            {
                entry.writesDepth = true
            }

            if builtIn == cast(u32, SpvBuiltIn.SampleMask) and output
            {
                entry.usesSampleMask = true
            }

            if not output
            {
                switch builtIn
                {
                case cast(u32, SpvBuiltIn.FragCoord):                                      entry.readsFragCoord = true
                case cast(u32, SpvBuiltIn.FrontFacing):                                    entry.readsFrontFacing = true
                case cast(u32, SpvBuiltIn.PointCoord):                                     entry.readsPointCoord = true
                case cast(u32, SpvBuiltIn.PrimitiveId):                                    entry.readsPrimitiveId = true
                case cast(u32, SpvBuiltIn.SampleId), cast(u32, SpvBuiltIn.SamplePosition): entry.readsSampleId = true
                case cast(u32, SpvBuiltIn.Layer), cast(u32, SpvBuiltIn.ViewportIndex):     entry.readsLayer = true
                default: break
                }
            }

            return
        }

        switch info.kind
        {
        case .Array:
            let elem = .typeOf(info.elem)
            for i in info.count
            {
                .addLeaves(entry,
                           info.elem,
                           slot + i * elem.words,
                           output,
                           location + i * .locationCount(info.elem),
                           component,
                           NoValue,
                           flat,
                           noPerspective,
                           centroid,
                           perSample)
            }

        case .Matrix:
            let column = .typeOf(info.elem)
            for i in info.count
            {
                .addLeaves(entry,
                           info.elem,
                           slot + i * column.words,
                           output,
                           location + i * .locationCount(info.elem),
                           component,
                           NoValue,
                           flat,
                           noPerspective,
                           centroid,
                           perSample)
            }

        case .Struct:
            var next = location
            for i in info.count
            {
                let member = ref .mod.members[info.first + i]
                var at     = next
                if member.location != NoValue
                {
                    at = member.location
                }

                .addLeaves(entry, member.type, slot + member.wordOffset, output, at, member.component, member.builtIn, flat or member.flat, noPerspective or member.noPerspective, centroid, perSample)
                next = at + .locationCount(member.type)
            }

        default:
            break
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
            result.kind = res.storage == cast(u32, SpvStorage.Uniform) ? DescriptorKind.UniformBuffer : DescriptorKind.StorageBuffer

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
            .applyMeshModes(ref entry, decl.mesh)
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
                let output  = storage == cast(u32, SpvStorage.Output)
                if not output and storage != cast(u32, SpvStorage.Input)
                {
                    continue
                }

                let firstLeaf = entry.leaves.count
                .addLeaves(ref entry, .typeOf(variable.type).elem, variable.ptrW1, output, .decoValue(id, .Location, 0), .decoValue(id, .Component), .decoValue(id, .BuiltIn, NoValue), .hasDeco(id, .Flat), .hasDeco(id, .NoPerspective), .hasDeco(id, .Centroid), .hasDeco(id, .Sample))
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
