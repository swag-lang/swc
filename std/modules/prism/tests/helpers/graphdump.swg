#global internal

using Core, Core.Math, Gpu.Vulkan

// Serializes what the renderer decided to do for its last frame on a [[RecordingDevice]] as text:
// the render graph (resources, live and dropped passes, the usage each pass makes of each
// resource, the barriers around it), the commands each live pass recorded (draws, instances,
// triangles, indirect draws, dispatches, push constants, copies, queries), the pipelines they
// used, and the resources the device holds. A golden of this text catches a pipeline, render
// graph or culling regression with no shader and no GPU involved.
//
// Format rules, so that a dump is the same on every host and a diff shows only a decision that moved:
//
// - One line per fact, LF line ends, ASCII only, indentation by two spaces per level.
// - Nothing that depends on the run: no handle value, pointer, timing, byte address or hash of the
//   shader text. A resource is named by the name the graph gives it (`#2` marks the second of the
//   same name in a frame); a pipeline by the order of its first use in the dump (`P1`, `P2`...)
//   together with the state it was created with. With [[GraphDumpOptions.shaders]], a pipeline also
//   carries the FNV-1a hash of its fragment source, so that a shader edit moves the dump; the
//   goldens leave it off, since a shader edit is checked by the CPU renderer's image goldens.
// - Floats print with four decimals, and `-0.0000` prints `0.0000`.
// - Passes keep the order the graph runs them in, resources the order they were declared in,
//   and the summaries of live resources by sorted key.

// What a dump leaves in or out.
struct GraphDumpOptions
{
    shaders:   bool            // Whether a pipeline carries the hash of its fragment shader source.
    resources: bool = true     // Whether the declared resources are listed.
    barriers:  bool = true     // Whether each barrier is listed under its pass.
    device:    bool            // Whether the live resources of the device are summarized.
}

// What the commands of one pass did, summed over the lists it was recorded in.
struct PassTally
{
    lists:        u32
    begins:       u32
    draws:        u32     // Direct draws, indexed or not.
    indexed:      u32
    instances:    u64
    triangles:    u64
    indirect:     u32     // Indirect draws and indirect mesh draws, whatever their count.
    indirectMax:  u64     // Draws they may expand to.
    meshGroups:   u64
    dispatches:   u32
    indirectDisp: u32
    groups:       u64
    pushes:       u32
    pushBytes:    u64
    copies:       u32
    mipmaps:      u32
    builds:       u32
    timestamps:   u32
    resets:       u32
    barriers:     u32
}

// A pipeline of a pass, with the draws it made there.
struct PassPipeline
{
    id:        u64
    draws:     u32
    triangles: u64
}

#[Swag.NoCopy]
struct GraphDump
{
    text:       String
    pipelines:  Array!{u64}        // Ids of the pipelines in the order the dump met them.
    names:      Array!{String}     // Display name of each graph resource.
    options:    GraphDumpOptions
    timestamps: u32
    resets:     u32
}

impl GraphDump
{
    // Returns `value` as text.
    func str!{T}(value: T)->String => Format.toString("%", value)

    // Returns the name of the case `value` of an enum, without its type.
    func nameOf!{T}(value: T)->String
    {
        var copy = value
        return Reflection.enumName(T, ref copy, fullyQualified: false)
    }

    // Returns `value` with four decimals; a negative zero prints as zero.
    func fixed(value: f32)->String
    {
        var result: #returntype
        if not Math.isFinite(value)
        {
            result = Math.isNaN(value) ? "nan" : (value < 0 ? "-inf" : "inf")
            return result
        }

        let scaled    = cast(s64, Math.round(cast(f64, value) * 10000))
        let magnitude = scaled < 0 ? -scaled : scaled
        let fraction  = Format.toString("%", magnitude % 10000)
        result += scaled < 0 ? "-" : ""
        result += Format.toString("%", magnitude / 10000)
        result += "."
        for _ in fraction.count until 4
        {
            result += "0"
        }

        result += fraction
        return result
    }

    // Returns the FNV-1a hash of `text`, which does not depend on the host: the product wraps.
    #[Swag.Safety(.Overflow, false)]
    func hashOf(text: string)->u64
    {
        var result = 14695981039346656037_u64
        for c in text
        {
            result ^= c
            result *= 1099511628211
        }

        return result
    }

    // Counts one more draw or dispatch of pipeline `id` in `used`.
    func bump(used: *Array!{PassPipeline}, id: u64, triangles: u64)
    {
        for ref entry in deref used where entry.id == id
        {
            entry.draws     += 1
            entry.triangles += triangles
            return
        }

        used.add(PassPipeline{id, 1, triangles})
    }

    // Returns the name the dump gives the pipeline `id`: `P` and its rank of first use, which is
    // allocated on the first mention.
    mtd pipelineName(id: u64)->String
    {
        for known, index in .pipelines where known == id
        {
            return Format.toString("P%", index + 1)
        }

        .pipelines.add(id)
        return Format.toString("P%", .pipelines.count)
    }

    mtd nameOfBuffer(graph: *const RenderGraph, id: u64)->String
    {
        for entry, index in graph.resources where entry.kind == .Buffer and entry.buffer.id == id
        {
            return .names[index]
        }

        return "buffer?"
    }

    mtd nameOfTexture(graph: *const RenderGraph, id: u64)->String
    {
        for entry, index in graph.resources where entry.kind == .Texture and entry.texture.id == id
        {
            return .names[index]
        }

        return "texture?"
    }

    mtd nameOfTarget(graph: *const RenderGraph, id: u64)->String
    {
        for entry, index in graph.resources where entry.kind == .Target and entry.physical.id == id
        {
            return .names[index]
        }

        return "target?"
    }

    mtd nameOfStructure(graph: *const RenderGraph, id: u64)->String
    {
        for entry, index in graph.resources where entry.kind == .AccelerationStructure and entry.structure.id == id
        {
            return .names[index]
        }

        return "structure?"
    }

    // Gives each resource of the frame its display name: the graph's name, numbered from the
    // second use of the name on.
    mtd nameResources(graph: *const RenderGraph)
    {
        .names.clear()
        for entry, index in graph.resources
        {
            var seen = 0
            for before in 0 until index where graph.resources[before].name == entry.name
            {
                seen += 1
            }

            var name = String.from(entry.name)
            if seen
            {
                name += "#"
                name += str(seen + 1)
            }

            .names.add(name)
        }
    }

    // Writes `line` indented by `depth` levels.
    mtd line(depth: u32, line: string)
    {
        for _ in depth
        {
            .text += "  "
        }

        .text += line
        .text += "\n"
    }

    // Returns the description of a pipeline of the device: the state it was created with.
    mtd describePipeline(device: *const RecordingDevice, id: u64)->String
    {
        let pipeline = device.pipeline(id)
        var result: #returntype
        if pipeline.compute
        {
            result = "compute"
            return result
        }

        result += pipeline.mesh ? "mesh" : "graphics"
        result += ", cull "
        result += nameOf(pipeline.cullMode)
        result += ", front "
        result += nameOf(pipeline.frontFace)
        result += ", depth "
        if pipeline.depthTest
        {
            result += "test "
            result += nameOf(pipeline.depthCompare)
            result += pipeline.depthWrite ? "+write" : ""
        }
        else
        {
            result += "off"
        }

        result += ", blend "
        result += nameOf(pipeline.blend)
        result += ", bias "
        result += fixed(pipeline.depthBias)
        result += "/"
        result += fixed(pipeline.slopeBias)
        result += ", color "
        result += pipeline.colorWrite ? "write" : "off"
        result += ", a2c "
        result += pipeline.alphaToCoverage ? "on" : "off"
        result += ", target "
        if pipeline.attachments.noColor
        {
            result += "none"
        }
        else
        {
            result += nameOf(pipeline.attachments.color)
            result += "x"
            result += str(pipeline.attachments.colorCount)
        }

        result += pipeline.attachments.depth ? "+depth" : ""
        if pipeline.attachments.samples
        {
            result += " s"
            result += str(pipeline.attachments.samples)
        }

        if .options.shaders
        {
            result += ", fs "
            result += Format.toString("%{x}", hashOf(pipeline.fragment.toString()))
        }

        return result
    }

    // Describes the resource `index` of the frame.
    mtd describeResource(device: *const RecordingDevice, graph: *const RenderGraph, index: u32)->String
    {
        let entry  = graph.resources[index]
        var result = String.from(.names[index])
        result += " "
        switch entry.kind
        {
        case .Target:
            var desc = entry.desc
            if entry.imported
            {
                desc = device.targetDescs[entry.physical.id - 1]
            }

            result += "target "
            result += str(desc.width)
            result += "x"
            result += str(desc.height)
            result += " "
            result += nameOf(desc.format)
            for color in 1 until desc.colorCount
            {
                result += "+"
                result += nameOf(desc.extraFormats[color - 1])
            }

            result += " s"
            result += str(desc.samples)
            result += desc.sampled ? " sampled" : ""
            result += desc.sampledDepth ? " sampled-depth" : ""

        case .Texture:
            var desc = entry.textureDesc
            if entry.imported
            {
                desc = device.texture(entry.texture.id)
            }

            result += "texture "
            result += str(desc.width)
            result += "x"
            result += str(desc.height)
            if desc.dimension == .Texture3D
            {
                result += "x"
                result += str(desc.depth)
            }
            else if desc.dimension == .Array2D
            {
                result += "x"
                result += str(desc.layers)
            }

            result += " "
            result += nameOf(desc.format)
            result += desc.dimension != .Texture2D ? " " : ""
            result += desc.dimension != .Texture2D ? nameOf(desc.dimension) : ""
            if desc.levels
            {
                result += " levels "
                result += str(desc.levels)
            }
            else
            {
                result += desc.mipmaps ? " mips" : ""
            }

            result += desc.storage ? " storage" : ""
            result += desc.renderable ? " renderable" : ""

        case .Buffer:
            var desc = entry.bufferDesc
            if entry.imported
            {
                desc = device.bufferDescs[entry.buffer.id - 1]
            }

            result += "buffer "
            result += str(desc.size)
            result += " bytes "
            result += nameOf(desc.usage)

        case .AccelerationStructure:
            result += "acceleration structure"
        }

        if entry.imported
        {
            result += ", imported"
        }
        else if entry.history
        {
            result += entry.previous ? ", history previous" : ", history"
        }
        else
        {
            result += ", transient"
        }

        return result
    }

    // Describes `barrier` of a pass.
    mtd describeBarrier(graph: *const RenderGraph, barrier: Barrier)->String
    {
        var result: String
        switch barrier.resource
        {
        case .Buffer:  result = .nameOfBuffer(graph, barrier.buffer.id)
        case .Texture: result = .nameOfTexture(graph, barrier.texture.id)
        case .Target:  result = .nameOfTarget(graph, barrier.target.id)
        case .AccelerationStructure: result = .nameOfStructure(graph, barrier.structure.id)
        }

        result += barrier.resource == .Target and barrier.aspect == .Depth ? " depth " : " "
        result += nameOf(barrier.before)
        result += "->"
        result += nameOf(barrier.after)
        if barrier.beforeStages != .All or barrier.afterStages != .All
        {
            result += " stages "
            result += nameOf(barrier.beforeStages)
            result += "->"
            result += nameOf(barrier.afterStages)
        }

        if barrier.fromQueue != barrier.toQueue
        {
            result += " queue "
            result += nameOf(barrier.fromQueue)
            result += "->"
            result += nameOf(barrier.toQueue)
        }

        if barrier.levelCount or barrier.faceCount
        {
            result += Format.toString(" levels %+%", barrier.level, barrier.levelCount)
            result += Format.toString(" faces %+%", barrier.face, barrier.faceCount)
        }

        result += barrier.discardContent ? " discard" : ""
        result += barrier.aliased ? " aliased" : ""
        return result
    }

    // Writes the lines of the pass `index` of the graph.
    mtd dumpPass(device: *const RecordingDevice, graph: *const RenderGraph, index: u32)
    {
        let entry = graph.passes[index]
        var tally:       PassTally
        var perPipeline: Array!{PassPipeline}
        var begins:      Array!{String}
        var pushSizes:   Array!{u64}
        var barriers:    Array!{String}
        tally.lists = entry.listCount
        for part in entry.listCount
        {
            let list = ref graph.lists[entry.firstList + part]
            var current: u64
            for command in list.commands
            {
                switch command.kind
                {
                case .BeginPass:
                    tally.begins += 1
                    var begin = String.from("pass into ")
                    begin += .nameOfTarget(graph, command.target.id)
                    if command.keep
                    {
                        begin += ", keep color"
                        begin += command.clearKeptDepth ? ", clear depth " : ", keep depth"
                        begin += command.clearKeptDepth ? fixed(command.clearDepth) : ""
                    }
                    else
                    {
                        begin += ", clear "
                        begin += .color(command.clearColor)
                        begin += ", depth "
                        begin += fixed(command.clearDepth)
                    }

                    begins.add(begin)

                case .BeginTexturePass:
                    tally.begins += 1
                    var begin = String.from("texture pass into ")
                    begin += .nameOfTexture(graph, command.texture.id)
                    begin += ", images "
                    begin += str(command.count ? command.count : 1)
                    begin += ", level "
                    begin += str(command.level)
                    begin += ", clear "
                    begin += .color(command.clearColor)
                    begins.add(begin)

                case .BeginDepthPass:
                    tally.begins += 1
                    let region = command.region
                    var begin  = String.from("depth pass into ")
                    begin += .nameOfTexture(graph, command.texture.id)
                    begin += ", level "
                    begin += str(command.level)
                    begin += ", region "
                    begin += Format.toString("%,%", region.x, region.y)
                    begin += " "
                    begin += Format.toString("%x%", region.width, region.height)
                    begin += ", clear "
                    begin += fixed(command.clearDepth)
                    begins.add(begin)

                case .SetPipeline:
                    current = command.pipeline.id

                case .SetPushConstants:
                    tally.pushes    += 1
                    tally.pushBytes += command.dataSize
                    var known = false
                    for size in pushSizes where size == command.dataSize
                    {
                        known = true
                    }

                    if not known
                    {
                        pushSizes.add(command.dataSize)
                    }

                case .Draw, .DrawIndexed:
                    let instances = command.kind == .DrawIndexed and command.instances ? cast(u64, command.instances) : 1
                    let triangles = cast(u64, command.count / 3) * instances
                    tally.draws     += 1
                    tally.indexed   += command.kind == .DrawIndexed ? 1 : 0
                    tally.instances += instances
                    tally.triangles += triangles
                    bump(ref perPipeline, current, triangles)

                case .DrawIndirect, .DrawIndexedIndirect, .DrawIndexedIndirectCount,
                     .DrawMeshTasksIndirect, .DrawMeshTasksIndirectCount:
                    tally.indirect    += 1
                    tally.indirectMax += command.count
                    bump(ref perPipeline, current, 0)

                case .DrawMeshTasks:
                    tally.meshGroups += cast(u64, command.groups[0]) * command.groups[1] * command.groups[2]
                    bump(ref perPipeline, current, 0)

                case .Dispatch:
                    tally.dispatches += 1
                    tally.groups     += cast(u64, command.groups[0]) * command.groups[1] * command.groups[2]
                    bump(ref perPipeline, current, 0)

                case .DispatchIndirect:
                    tally.indirectDisp += 1
                    bump(ref perPipeline, current, 0)

                case .CopyBuffer, .CopyBufferToTexture:
                    tally.copies += 1

                case .GenerateMipmaps:
                    tally.mipmaps += 1

                case .BuildAccelerationStructure:
                    tally.builds += 1

                case .WriteTimestamp:
                    tally.timestamps += 1

                case .ResetQueries:
                    tally.resets += 1

                case .Barrier:
                    for barrier in list.barriersOf(command)
                    {
                        tally.barriers += 1
                        barriers.add(.describeBarrier(graph, barrier))
                    }

                default:
                    break
                }
            }
        }

        var head = Format.toString("pass % \"", index)
        head += entry.name
        head += "\" "
        head += nameOf(entry.kind)
        head += ", queue "
        head += nameOf(entry.queue)
        head += entry.signal ? ", signals" : ""
        if entry.split
        {
            head += ", split "
            head += str(entry.items)
        }

        .line(1, head.toString())
        var uses: String
        for access in graph.accesses.toSlice()[entry.firstAccess until entry.firstAccess + entry.accessCount]
        {
            uses += uses.count ? ", " : ""
            uses += .names[access.resource]
            uses += ":"
            uses += nameOf(access.usage)
        }

        if uses.count
        {
            .line(2, Format.toString("uses %", uses).toString())
        }

        for begin in begins
        {
            .line(2, begin.toString())
        }

        var counts: String
        if tally.draws or tally.indirect or tally.meshGroups
        {
            counts += Format.toString("draws % (indexed %)", tally.draws, tally.indexed)
            counts += Format.toString(", instances %", tally.instances)
            counts += Format.toString(", triangles %", tally.triangles)
            if tally.indirect
            {
                counts += Format.toString(", indirect % (up to %)", tally.indirect, tally.indirectMax)
            }

            if tally.meshGroups
            {
                counts += Format.toString(", mesh groups %", tally.meshGroups)
            }
        }

        if tally.dispatches or tally.indirectDisp
        {
            counts += counts.count ? "; " : ""
            counts += Format.toString("dispatches % (groups %)", tally.dispatches, tally.groups)
            counts += Format.toString(", indirect dispatches %", tally.indirectDisp)
        }

        if tally.copies or tally.mipmaps or tally.builds
        {
            counts += counts.count ? "; " : ""
            counts += Format.toString("copies %, mip builds %", tally.copies, tally.mipmaps)
            counts += Format.toString(", structure builds %", tally.builds)
        }

        if counts.count
        {
            .line(2, counts.toString())
        }

        if tally.pushes
        {
            pushSizes.sort()
            var sizes: String
            for size in pushSizes
            {
                sizes += sizes.count ? "," : ""
                sizes += str(size)
            }

            var pushes = Format.toString("push constants %", tally.pushes)
            pushes += Format.toString(", bytes %", tally.pushBytes)
            pushes += ", sizes "
            pushes += sizes
            .line(2, pushes.toString())
        }

        .timestamps += tally.timestamps
        .resets     += tally.resets
        if tally.timestamps != 2 or tally.resets != 1
        {
            .line(2, Format.toString("queries: % timestamps, % resets", tally.timestamps, tally.resets).toString())
        }

        for used in perPipeline
        {
            var pipeline = .pipelineName(used.id)
            pipeline += ": "
            pipeline += str(used.draws)
            pipeline += device.pipeline(used.id).compute ? " dispatches" : " draws"
            if used.triangles
            {
                pipeline += ", "
                pipeline += str(used.triangles)
                pipeline += " triangles"
            }

            .line(2, pipeline.toString())
        }

        if .options.barriers
        {
            .line(2, Format.toString("barriers %", tally.barriers).toString())
            for barrier in barriers
            {
                .line(3, barrier.toString())
            }
        }
    }

    // Returns `color` as four decimals separated by commas.
    func color(value: Vector4)->String
    {
        var result = fixed(value.x)
        result += ","
        result += fixed(value.y)
        result += ","
        result += fixed(value.z)
        result += ","
        result += fixed(value.w)
        return result
    }

    // Summarizes the live resources of `device` by kind and description.
    mtd dumpDevice(device: *const RecordingDevice)
    {
        var textures: Array!{String}
        for texture in device.textures where device.owns(texture.id, .Texture)
        {
            let desc  = texture.desc
            var shape = nameOf(desc.format)
            shape += " "
            shape += str(desc.width)
            shape += "x"
            shape += str(desc.height)
            if desc.dimension != .Texture2D
            {
                shape += " "
                shape += nameOf(desc.dimension)
            }

            if desc.levels
            {
                shape += " levels "
                shape += str(desc.levels)
            }
            else
            {
                shape += desc.mipmaps ? " mips" : ""
            }

            shape += desc.storage ? " storage" : ""
            shape += desc.renderable ? " renderable" : ""
            textures.add(shape)
        }

        var targets: Array!{String}
        var buffers: Array!{String}
        var others:  [9] u32
        for kind, index in device.kinds
        {
            switch kind
            {
            case .Target:
                let desc  = device.targetDescs[index]
                var shape = nameOf(desc.format)
                shape += " "
                shape += str(desc.width)
                shape += "x"
                shape += str(desc.height)
                shape += " s"
                shape += str(desc.samples)
                shape += desc.sampled ? " sampled" : ""
                targets.add(shape)

            case .Buffer:
                let desc  = device.bufferDescs[index]
                var shape = nameOf(desc.memory)
                shape += " "
                shape += str(desc.size)
                shape += " bytes "
                shape += nameOf(desc.usage)
                buffers.add(shape)

            default:
                others[cast(u32, kind)] += 1
            }
        }

        .line(0, "device")
        .summary("textures", ref textures)
        .summary("targets", ref targets)
        .summary("buffers", ref buffers)
        var other = Format.toString("pipelines %", others[cast(u32, RecordedKind.Pipeline)])
        other += Format.toString(", samplers %", others[cast(u32, RecordedKind.Sampler)])
        other += Format.toString(", query pools %", others[cast(u32, RecordedKind.QueryPool)])
        other += Format.toString(", heaps %", others[cast(u32, RecordedKind.Heap)])
        other += Format.toString(", acceleration structures %", others[cast(u32, RecordedKind.AccelerationStructure)])
        .line(1, other.toString())
        var tables = Format.toString("descriptors: % textures", device.liveEntries(.Texture))
        tables += Format.toString(", % samplers", device.liveEntries(.Sampler))
        tables += Format.toString(", % buffers", device.liveEntries(.Buffer))
        tables += Format.toString(", % storage textures", device.liveEntries(.StorageTexture))
        .line(1, tables.toString())
    }

    // Writes `title`, the number of `keys` and each distinct key with its count, sorted.
    mtd summary(title: string, keys: *Array!{String})
    {
        keys.sort()
        var head = String.from(title)
        head += " "
        head += str(keys.count)
        .line(1, head.toString())
        var index = 0_u64
        while index < keys.count
        {
            var run = 1_u64
            while index + run < keys.count and keys[index + run] == keys[index]
            {
                run += 1
            }

            var entry = str(run)
            entry += "x "
            entry += keys[index]
            .line(2, entry.toString())
            index += run
        }
    }
}

// Returns the dump of the last frame `renderer` rendered on `device`, headed by `title`.
func dumpFrame(title: string, renderer: *const Renderer, device: *const RecordingDevice, options: GraphDumpOptions = {})->String
{
    var dump: GraphDump
    dump.options = options
    let graph = ref renderer.graph
    dump.nameResources(graph)
    dump.line(0, Format.toString("# %", title).toString())

    var live      = 0
    var dropped: String
    var dropCount = 0
    for pass in graph.passes
    {
        if pass.live
        {
            live += 1
        }
        else
        {
            dropCount += 1
            dropped   += dropped.count ? ", " : ""
            dropped   += pass.name
        }
    }

    dump.line(0, Format.toString("graph: % resources, % passes (% live, % dropped)", graph.resources.count, graph.passes.count, live, dropCount).toString())
    if dropCount
    {
        dump.line(1, Format.toString("dropped: %", dropped).toString())
    }

    let stats = graph.stats
    dump.line(1, Format.toString("transient: % resources, % placed, % bytes alone, peak %, taken %", stats.resources, stats.placed, stats.resourceBytes, stats.peakBytes, stats.transientBytes).toString())

    if options.resources
    {
        dump.line(0, "resources")
        for entry, index in graph.resources where entry.imported or entry.needed or entry.transient or entry.history
        {
            dump.line(1, dump.describeResource(device, graph, cast(u32, index)).toString())
        }
    }

    dump.line(0, "passes")
    var draws, dispatches, triangles: u64
    for pass, index in graph.passes where pass.live
    {
        dump.dumpPass(device, graph, cast(u32, index))
        for part in pass.listCount
        {
            for command in graph.lists[pass.firstList + part].commands
            {
                switch command.kind
                {
                case .Draw, .DrawIndexed:
                    draws     += 1
                    triangles += cast(u64, command.count / 3) * (command.kind == .DrawIndexed and command.instances ? command.instances : 1)

                case .Dispatch, .DispatchIndirect:
                    dispatches += 1

                default:
                    break
                }
            }
        }
    }

    dump.line(0, "pipelines")
    for id, index in dump.pipelines
    {
        dump.line(1, Format.toString("P%: %", index + 1, dump.describePipeline(device, id)).toString())
    }

    dump.line(0, Format.toString("totals: % live passes, % draws, % triangles, % dispatches", live, draws, triangles, dispatches).toString())
    dump.line(1, Format.toString("queries: % timestamps, % resets (a pass has two timestamps and one reset unless listed)", dump.timestamps, dump.resets).toString())
    if device.violations.count
    {
        dump.line(0, Format.toString("violations %", device.violations.count).toString())
        for violation in device.violations
        {
            dump.line(1, violation.toString())
        }
    }

    if options.device
    {
        dump.dumpDevice(device)
    }

    return dump.text
}

// What a dump of a scene renders, and on which device.
struct GraphRun
{
    size:         u32 = 64     // Side of the square target, in pixels.
    frames:       u32 = 2      // Frames rendered; the dump is that of the last, once the histories are filled.
    dump:         GraphDumpOptions
    primitiveIds: bool     // Whether the device gives fragment shaders their triangle index.
    int64:        bool     // Whether the device has 64-bit atomics in fragment shaders.
    indirectFirstInstance: bool     // Whether indirect draws can name a nonzero first instance.
    meshShaders:  bool     // Whether the device draws through task and mesh stages.
    lenient:      bool     // Whether a state violation of the device is listed in the dump instead of failing the test.
    camera:       maybe *OrbitCamera     // Camera of every frame; the scene's fitted camera by default.
}

// Renders `run.frames` frames of `scene` from the front into a square target on a fresh
// [[RecordingDevice]] with `settings`, and returns the dump of the last frame.
func dumpScene(title: string, scene: *Scene, settings: RenderSettings, run: GraphRun = {})->String fail
{
    var device: RecordingDevice
    device.featureSet.primitiveIds         = run.primitiveIds
    device.featureSet.fragmentInt64Atomics = run.int64
    device.featureSet.indirectFirstInstance = run.indirectFirstInstance
    device.featureSet.meshShaders          = run.meshShaders
    device.lenient = run.lenient
    if run.meshShaders
    {
        device.featureSet.maxMeshOutputVertices       = 64
        device.featureSet.maxMeshOutputPrimitives     = 124
        device.featureSet.maxMeshWorkGroupInvocations = 32
        device.featureSet.maxTaskWorkGroupInvocations = 32
        device.featureSet.maxTaskPayloadBytes         = 16384
        device.featureSet.maxMeshTaskGroups           = 65535
    }

    let gpu: IDevice = ref device
    var renderer     = try Renderer.create(gpu, {cook: {enabled: false}})
    renderer.settings = settings
    try renderer.upload(scene)
    settleUploadedImages(ref renderer)
    var world: RenderWorld
    world.extract(scene)
    var camera: OrbitCamera
    discard camera.fitScene(scene)
    if run.camera
    {
        camera = deref run.camera
    }

    let target = try gpu.createTarget({width: run.size, height: run.size})
    defer gpu.destroyTarget(target)
    for _ in run.frames
    {
        try renderer.render(ref world, camera, target, {0, 0, 0, 1})
    }

    return dumpFrame(title, ref renderer, ref device, run.dump)
}

// Compares `text` with the golden `name` under the goldens of the module. In the Release
// configuration, which records and promotes goldens, this is [[Pixel.Testing.assertGoldenText]];
// in the others, which cannot, the golden is only read, so that a dump is checked against the same
// file whatever the program configuration.
func assertGraph(text: string, name: string, loc = #callerlocation)
{
    #static if #cfg == "release"
    {
        Pixel.Testing.assertGoldenText(text, name, loc)
    }
    else
    {
        var path = Path.combine(testSourceRoot(loc), "goldens", name)
        path += ".txt"
        let expected = catch File.readAllText(path.toString(), normalizeEol: true)
        {
            Swag.check(false, "the golden cannot be read", loc)
            return
        }

        if expected.toString() != text
        {
            // As the release configuration does, keep what was produced beside the golden.
            var actual = Path.combine(testSourceRoot(loc), "goldens", name)
            actual += ".actual.txt"
            discard catch File.writeAllText(actual.toString(), text)
            Swag.check(false, "the dump differs from its golden", loc)
        }
    }
}

// Renders `scene` as [[dumpScene]] does, compares the dump with the golden `name`, and returns it.
func graphGolden(name: string, scene: *Scene, settings: RenderSettings, run: GraphRun = {}, loc = #callerlocation)->String fail
{
    let text = try dumpScene(name, scene, settings, run)
    assertGraph(text.toString(), name, loc)
    return text
}
