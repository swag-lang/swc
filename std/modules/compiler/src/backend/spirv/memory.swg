#global #[Swag.StrictSafety]
#global internal

using Core

// Names what an address starts from.
enum PlaceRoot: u8
{
    None               // A number, which is not an address
    Constants          // The push constants
    Specialization     // What the program gives when it makes the pipeline
    Input              // What the previous stage gives
    Output             // What the next stage gets
    Resource           // What is behind a descriptor
    Payload            // What a task gives to its meshes
    Workgroup          // A variable of the workgroup
    Slot               // A stack variable
    Data               // The data of the module, which never changes
}

// Holds a part of an address that only the device knows: `scale` times the value `id`, in 32 bits.
struct PlaceTerm
{
    id:    u32
    scale: s64
}

private const MaxPlaceTerms = 6_u32

// Describes an address as the sum of what it starts from, a constant and some terms.
struct SpirvPlace
{
    root:       PlaceRoot
    isUniform:  bool     // Every invocation has the same descriptor
    isUnknown:  bool     // The address cannot be written that way
    termCount:  u8
    index:      u32     // Table of the descriptor or of the variable, stack variable, or parameter of the entry point
    descriptor: u32     // Id of the index in the table
    descriptorOffset: u32 = NoValue     // Byte offset of the descriptor in the push constants, if known
    offset:     s64     // Constant part
    terms:      [MaxPlaceTerms] PlaceTerm
}

impl SpirvPlace
{
    // Returns the place `offset` bytes after this one.
    mtd const moved(offset: u64)->SpirvPlace
    {
        var result = deref me
        result.offset += #wrap cast #bit(s64, offset)
        return result
    }

    mtd addTerm(id: u32, scale: s64)
    {
        for i in .termCount where .terms[i].id == id
        {
            .terms[i].scale += scale
            return
        }

        if .termCount == MaxPlaceTerms
        {
            .isUnknown = true
            return
        }

        .terms[.termCount] = {id, scale}
        .termCount         += 1
    }

    // Adds `scale` times another place, of which at most one is an address.
    mtd addPlace(other: SpirvPlace, scale: s64)
    {
        if other.root != .None
        {
            .isUnknown  = .isUnknown or .root != .None or scale != 1
            .root       = other.root
            .index      = other.index
            .descriptor = other.descriptor
            .descriptorOffset = other.descriptorOffset
            .isUniform  = other.isUniform
        }

        .isUnknown = .isUnknown or other.isUnknown
        .offset    += #wrap other.offset * #wrap scale
        for i in other.termCount
        {
            .addTerm(other.terms[i].id, other.terms[i].scale * #wrap scale)
        }
    }
}

// Holds an index of an access: the sum of a constant and of some terms.
private struct AccessStep
{
    constant: u32
    count:    u32
    terms:    [MaxPlaceTerms] PlaceTerm
}

private const MaxSteps = 12_u32

// Describes how to reach a value from the variable that holds it.
private struct AccessPath
{
    isFound: bool
    isGap:   bool       // Nothing is there: the bytes between two fields, or after the last one
    leaf:    IrType     // What the variable has there
    lane:    u32        // First lane of the leaf to use
    count:   u32
    steps:   [MaxSteps] AccessStep
}

// Declares the memories of a shader, and reads and writes them.
//
// Each access follows the types of the source when it can, so that a device sees one load for a vector and one index for
// an array. One that does not, after a cast, sees a buffer as numbers of 32 bits.
struct SpirvMemory
{
    failure:      String     // What a shader cannot do, once it was asked
    wordAccesses: u32        // Accesses that see a buffer as words
    splitVectors: u32        // Vectors that are read or written one lane at a time

    private
    {
        #[Swag.View]
        module:     maybe *const IrModule
        #[Swag.View]
        function:   maybe *IrFunction
        #[Swag.View]
        shader:     maybe *const IrShader
        #[Swag.View]
        words:      maybe *SpirvWords
        #[Swag.View]
        stage:      maybe *SpirvStage
        layouts:    Array!{IrLayout}     // Those of the module, then those of the variables themselves
        types:      Array!{u32}          // Id of each layout, or zero
        plains:     Array!{u32}          // The same without the places of the members, for what no other program sees
        views:      Array!{ResourceView}
        slotIds:    Array!{u32}
        slotTypes:  Array!{u32}     // Layout of each stack variable
        groupIds:   Array!{u32}     // Variable of the workgroup that each table gives, or zero
        tables:     Array!{DataTable}
        constants:  u32             // Variable of the push constants, or zero
        constantsAsWords: bool      // Access the host layout by words instead of typed fields.
        parameterBuffer:  bool      // The sole physical push word indexes the logical arguments.
        payload:    u32             // Variable of what a task gives to its meshes, or zero
        choices:    Array!{u32}     // Constant of each word of the specialization, or zero
        choiceList: u32             // Variable with all of them, or zero
        indexes:    Array!{KnownIndex}
        records:    Array!{KnownRecord}
    }
}

// Holds a variable for the buffers of a table, whose elements have one type.
private struct ResourceView
{
    kind:         IrResourceKind
    set, binding: u32
    layout:       u32     // Layout of an element
    list:         u32     // Layout of the array of them
    id:           u32
    block:        u32     // Id of the structure around the array
    isWritten:    bool
}

// Holds a variable with a part of the data of the module.
private struct DataTable
{
    offset, size: u64
    lane:         IrType
    id:           u32
}

// Remembers an index that the current block has computed.
private struct KnownIndex
{
    step: AccessStep
    id:   u32
}

// Remembers an element of a buffer that was read whole.
private struct KnownRecord
{
    place: SpirvPlace     // Its first byte
    id:    u32
}

impl SpirvMemory
{
    // Starts a shader, whose entry point is `function`.
    mtd start(module: *const IrModule, shader: *const IrShader, function: *IrFunction, stage: *SpirvStage, words: *SpirvWords, parameterBuffer: bool)
        where .module keeps module
        where .shader keeps shader
        where .function keeps function
        where .stage keeps stage
        where .words keeps words
        where ends .failure
        where ends .choices
        where ends .types
        where ends .plains
        where ends .views
        where ends .slotIds
        where ends .slotTypes
        where ends .groupIds
    {
        .module       = module
        .shader       = shader
        .function     = function
        .stage        = stage
        .words        = words
        .failure      = String{}
        .wordAccesses = 0
        .splitVectors = 0
        .layouts      = module.device.layouts
        .constants    = 0
        let constants = shader.layoutOf(.Constants)
        .parameterBuffer  = parameterBuffer
        // A large logical argument can include byte fields, which a typed block omits.
        // Its physical variant reads exactly the same host words from storage.
        .constantsAsWords = parameterBuffer or
                            constants != NoValue and
                            (not .validBlockLayout(constants) or
                             shader.stage == .Compute and .layouts[constants].size > PortablePushBytes and not .isWhole(constants))
        .payload      = 0
        .choiceList   = 0
        let choices = shader.layoutOf(.Specialization)
        reset(ref .choices, choices == NoValue ? 0_u32 : (module.device.layouts[choices].size + 3) / 4, 0)
        .views.clear()
        .tables.clear()
        .indexes.clear()
        reset(ref .types, .layouts.count, 0)
        reset(ref .plains, .layouts.count, 0)
        reset(ref .slotIds, function.slots.count, 0)
        reset(ref .slotTypes, function.slots.count, NoValue)
        reset(ref .groupIds, module.device.resources.count, 0)
    }

    // Forgets the indexes that the code before has computed: it does not always run.
    mtd startBlock()
    {
        .indexes.clear()
        .records.clear()
    }

    // Returns the variable that holds a ray, or zero when `place` is not the one of such a variable.
    mtd rayOf(place: SpirvPlace)->u32
        where ends .failure
    {
        let isRay = place.root == .Slot and
                    not place.isUnknown and
                    .function!.slots[place.index].layout != NoValue and
                    .layouts[.function!.slots[place.index].layout].kind == .Ray
        if not isRay
        {
            .refuse("a ray that is not in a variable of its own")
        }

        return isRay ? .slotIds[place.index] : 0
    }

    // Forgets what was read, since the memory can have changed.
    mtd forgetReads() { .records.clear() }

    // Reads the whole element of a buffer that holds a place, for the next reads to take their part of it.
    //
    // `size` is the number of bytes that they read. A device splits such a read as it wants, and one that runs on a
    // processor finds the buffer once.
    mtd loadRecord(place: SpirvPlace, size: u64)
        where ends .failure
        where ends .types
        where ends .plains
        where ends .views
        where ends .words.code
    {
        const MaxUnused = 4_u32     // Bytes read for each one that is used
        if place.root != .Resource or place.isUnknown
        {
            return
        }

        let element = .module!.device.resources[place.index].layout
        let layout  = .layouts[element]
        if layout.kind != .Structure or
           layout.size > size * MaxUnused or
           not .isWhole(element) or not .validBufferElement(element) or
           .module.device.resources[place.index].kind == .CoherentBuffer or
           .recordAt(place)
        {
            return
        }

        let view   = ref .views[.viewOf(place.index, element)]
        let list   = .layouts[view.list]
        var start  = place
        var offset = place.offset
        var step: AccessStep
        if not .isMultiple(place, list.stride, ref step, ref offset)
        {
            return
        }

        start.offset -= offset
        let words   = unwrap .words
        let type    = .typeOf(element)
        let base    = view.id
        let pointer = .chain(.StorageBuffer, base, [place.descriptor, words.uint(0), .indexOf(step)], type, place.isUniform)
        .records.add(KnownRecord{start, words.compute(.Load, type, [pointer])})
    }

    // Declares the stack variables that are used, at the start of the function.
    mtd declareSlots(isUsed: [..] const bool)
        where ends .failure
        where ends .types
        where ends .plains
        where ends .words.code
    {
        for ref slot, i in .function!.slots where isUsed[i]
        {
            let layout = slot.layout != NoValue ? slot.layout : .addLayout(IrLayout{.Array, .Void, slot.size, 4, .wordLayout(), (slot.size + 3) / 4, 0, ""})
            let type   = .words!.pointerType(.Function, .typeOf(layout, isPlain: true))
            .slotTypes[i] = layout
            .slotIds[i]   = .words.compute(.Variable, type, [cast(u32, SpvStorage.Function)])
        }
    }

    // Says which memories the shader never writes, and in which each invocation sees what the others write, once it is whole.
    mtd finish()
        where ends .failure
    {
        for view in .views
        {
            if view.kind == .CoherentBuffer
            {
                .words!.decorateMember(view.block, 0, .Coherent)
            }

            if view.isWritten
            {
                if view.kind == .ReadBuffer
                {
                    .refuse("a write to a buffer that 'Shader.readBuffer' gives")
                }

                continue
            }

            .words!.decorateMember(view.block, 0, .NonWritable)
        }
    }

    // Returns the id of a type of the IR. A number narrower than 32 bits is in one of 32 bits.
    mtd typeOfIr(type: IrType)->u32
        where ends .failure
    {
        let words = unwrap .words
        if hasLanes(type)
        {
            return words.vectorType(.typeOfIr(laneOf(type)), laneCount(type))
        }

        switch type
        {
        case .Void:
            return words.typeOf(.TypeVoid)

        case .F32:
            return words.floatType()

        case .I64:
            words.use(.Int64)
            return words.typeOf(.TypeInt, [64, 0])

        case .F64, .V128, .V256:
            .refuse("a float of 64 bits")
            return words.floatType()

        default:
            return words.uintType()
        }
    }

    // Returns the variable of what a task gives to its meshes, or zero when the shader has none.
    mtd payloadId()->u32
        where ends .failure
    {
        let layout = .shader!.layoutOf(.Payload)
        if .payload == 0 and layout != NoValue
        {
            .payload = .words!.newGlobal(.TaskPayload, .typeOf(layout, isPlain: true))
        }

        return .payload
    }

    // Reads a value of type `type`, and returns its id.
    mtd load(place: SpirvPlace, type: IrType)->u32
        where ends .failure
        where ends .types
        where ends .plains
        where ends .views
        where ends .words.code
    {
        if .refuses(place)
        {
            return .words!.constantOf(.ConstantNull, .typeOfIr(type))
        }

        if place.root == .Data
        {
            return .loadData(place, type)
        }

        if type == .I8 or type == .I16
        {
            return .loadNarrow(place, type)
        }

        // A specialization or a packed push block is read by words.
        let isWords = place.root == .Specialization or (place.root == .Constants and .constantsAsWords)
        let path    = isWords ? AccessPath{} : .findPath(place, type)
        if path.isGap
        {
            return .words!.constantOf(.ConstantNull, .typeOfIr(type))
        }

        if path.isFound
        {
            let record = .recordAt(place)
            if record
            {
                // The first index is that of the element.
                var given: Array!{u32} = [record.id]
                for i in 1 until path.count
                {
                    given.add(path.steps[i].constant)
                }

                return .fromLeaf(.words!.compute(.CompositeExtract, .typeOfIr(path.leaf), given.toSlice()), ref path, type)
            }

            let pointer = .point(place, ref path, path.count, .typeOfIr(path.leaf))
            return .fromLeaf(.words!.compute(.Load, .typeOfIr(path.leaf), [pointer]), ref path, type)
        }

        if hasLanes(type)
        {
            .splitVectors += isWords ? 0_u32 : 1
            var lanes: Array!{u32}
            for i in laneCount(type)
            {
                var part = place
                part.offset += i * 4
                lanes.add(.load(part, laneOf(type)))
            }

            return .words!.compute(.CompositeConstruct, .typeOfIr(type), lanes.toSlice())
        }

        if type == .I64
        {
            // The low half comes first.
            var part = place
            part.offset += 4
            let halves = [.load(place, .I32), .load(part, .I32)]
            let both   = .words!.compute(.CompositeConstruct, .typeOfIr(.I32x2), halves)
            return .words.compute(.Bitcast, .typeOfIr(.I64), [both])
        }

        let word = .loadWord(place)
        return type == .I32 ? word : .words!.compute(.Bitcast, .typeOfIr(type), [word])
    }

    // Writes the value `id` of type `type`.
    mtd store(place: SpirvPlace, type: IrType, id: u32)
        where ends .failure
        where ends .types
        where ends .plains
        where ends .views
        where ends .words.code
    {
        if .refuses(place)
        {
            return
        }

        if place.root == .Data or
           place.root == .Constants or
           place.root == .Specialization or
           place.root == .Input or
           place.root == .Payload and
           .shader!.stage == .Mesh
        {
            .refuse("a write to what is constant")
            return
        }

        if type == .I8 or type == .I16
        {
            .refuse("a write of less than 32 bits")
            return
        }

        let words = unwrap .words
        let path  = .findPath(place, type)
        let lanes = laneCount(type)
        if path.isGap
        {
            return
        }

        if path.isFound and laneCount(path.leaf) == lanes
        {
            let leaf    = .typeOfIr(path.leaf)
            let pointer = .point(place, ref path, path.count, leaf, isWritten: true)
            words.emit(.Store, [pointer, laneOf(path.leaf) == laneOf(type) ? id : words.compute(.Bitcast, leaf, [id])])
            return
        }

        if hasLanes(type)
        {
            .splitVectors += path.isFound ? 0_u32 : 1
            for i in lanes
            {
                var part = place
                part.offset += i * 4
                .store(part, laneOf(type), words.compute(.CompositeExtract, .typeOfIr(laneOf(type)), [id, i]))
            }

            return
        }

        if type == .I64
        {
            let both = words.compute(.Bitcast, .typeOfIr(.I32x2), [id])
            for i in 2_u32
            {
                var part = place
                part.offset += i * 4
                .store(part, .I32, words.compute(.CompositeExtract, words.uintType(), [both, i]))
            }

            return
        }

        let word = type == .I32 ? id : words.compute(.Bitcast, words.uintType(), [id])
        words.emit(.Store, [.pointWord(place, isWritten: true), word])
    }

    // Changes a number of type `type` in one step that no other invocation cuts, and returns what it was.
    //
    // `given` holds what follows the memory in the instruction `op`.
    mtd change(op: SpvOp, place: SpirvPlace, type: IrType, isCompared: bool, given: [..] const u32)->u32
        where ends .failure
        where ends .types
        where ends .plains
        where ends .views
        where ends .words.code
    {
        let words = unwrap .words
        if .refuses(place) or place.root != .Resource and place.root != .Workgroup
        {
            .refuse("an atomic on something else than a buffer or a 'groupshared' variable")
            return words.constantOf(.ConstantNull, .typeOfIr(type))
        }

        let number  = .typeOfIr(type)
        let path    = .findPath(place, type)
        let isWhole = path.isFound and path.leaf == type
        if type == .I64
        {
            words.use(.Int64Atomics)
            if not isWhole
            {
                .refuse("an atomic on 64 bits that are not one number of its buffer")
                return words.constantOf(.ConstantNull, number)
            }
        }

        let pointer = isWhole ? .point(place, ref path, path.count, number, isWritten: true) : .pointWord(place, isWritten: true)
        let relaxed = words.uint(0)
        var operands: Array!{u32} = [pointer, words.uint(SpvDeviceScope), relaxed]
        if isCompared
        {
            operands.add(relaxed)
        }

        operands.add(given)
        return words.compute(op, number, operands.toSlice())
    }

    // Clears bytes, as words.
    mtd clear(place: SpirvPlace, size: u64)
        where ends .failure
        where ends .types
        where ends .plains
        where ends .views
        where ends .words.code
    {
        if .refuses(place)
        {
            return
        }

        if place.root == .Slot and
           place.offset == 0 and
           place.termCount == 0 and
           size >= .function!.slots[place.index].size
        {
            .words!.emit(.Store, [.slotIds[place.index], .words.constantOf(.ConstantNull, .typeOf(.slotTypes[place.index], isPlain: true))])
            return
        }

        for i in size / 4
        {
            var part = place
            part.offset += i * 4
            .store(part, .I32, .words!.uint(0))
        }
    }

    // Copies bytes, as words.
    mtd copy(target, source: SpirvPlace, size: u64)
        where ends .failure
        where ends .types
        where ends .plains
        where ends .views
        where ends .words.code
    {
        for i in size / 4
        {
            var read  = source
            var write = target
            read.offset  += i * 4
            write.offset += i * 4
            .store(write, .I32, .load(read, .I32))
        }
    }

    // Returns the constant of type `type` that has these words.
    mtd constant(type: IrType, bits: [4] u32)->u32
        where ends .failure
    {
        let words = unwrap .words
        let id    = .typeOfIr(type)
        if type == .I8 or type == .I16
        {
            return words.uint(bits[0] & (type == .I8 ? 0xFF_u32 : 0xFFFF))
        }

        if type == .I64
        {
            return words.constantOf(.Constant, id, [bits[0], bits[1]])
        }

        if not hasLanes(type)
        {
            return words.constantOf(.Constant, id, [bits[0]])
        }

        var lanes: Array!{u32}
        for i in laneCount(type)
        {
            lanes.add(words.constantOf(.Constant, .typeOfIr(laneOf(type)), [bits[i]]))
        }

        return words.constantOf(.ConstantComposite, id, lanes.toSlice())
    }

    mtd refuse(what: string)
        where ends .failure
    {
        if .failure.count == 0
        {
            .failure = String.from(what)
        }
    }
}

// ------------------------------------------------------------------------------------------------
// Types
private impl SpirvMemory
{
    // Returns the element that was read whole around a place, or null.
    mtd recordAt(place: SpirvPlace)->maybe *KnownRecord
    {
        if place.root != .Resource
        {
            return null
        }

        let size = .layouts[.module!.device.resources[place.index].layout].size
        for ref record in .records
        {
            let first = ref record.place
            if place.index == first.index and
               place.descriptor == first.descriptor and
               place.termCount == first.termCount and
               place.terms == first.terms and
               place.offset >= first.offset and
               place.offset < first.offset + size
            {
                return record
            }
        }

        return null
    }

    // Tells whether every member of a type is declared.
    mtd isWhole(layout: u32)->bool
    {
        let it = .layouts[layout]
        if it.kind == .Array
        {
            return .isWhole(it.element)
        }

        if it.kind != .Structure
        {
            return .canDeclare(layout)
        }

        for ref member in .module!.device.membersOf(ref it) where not .isWhole(member.layout)
        {
            return false
        }

        return true
    }

    mtd refuses(place: SpirvPlace)->bool
    {
        if place.isUnknown or place.root == .None
        {
            .refuse("an address whose memory is only known when it runs")
        }

        return .failure.count != 0
    }

    mtd addLayout(layout: IrLayout)->u32
    {
        .layouts.add(layout)
        .types.add(0)
        .plains.add(0)
        return cast(u32, .layouts.count - 1)
    }

    // Returns the layout of a number of 32 bits.
    mtd wordLayout()->u32
    {
        for ref layout, i in .layouts where layout.kind == .Scalar and layout.type == .I32
        {
            return cast(u32, i)
        }

        return .addLayout(IrLayout{.Scalar, .I32, 4, 0, 0, 1, 0, ""})
    }

    // Tells whether the device can have a type in a memory that others see. It has no number of 8 or 16 bits there.
    mtd const canDeclare(layout: u32)->bool
    {
        let it = .layouts[layout]
        switch it.kind
        {
        case .Scalar: return it.type != .I8 and it.type != .I16
        case .Array:  return .canDeclare(it.element)
        default:      return true
        }
    }

    // Returns the type of a layout. `isPlain` leaves out the places of the members and of the elements.
    mtd typeOf(layout: u32, isPlain = false)->u32
        where ends .failure
    {
        let known = isPlain ? .plains[layout] : .types[layout]
        if known != 0
        {
            return known
        }

        let words = unwrap .words
        let it    = .layouts[layout]
        var id    = 0_u32
        switch it.kind
        {
        case .Ray:
            words.use(.RayQuery)
            id = words.typeOf(.TypeRay)

        case .Scalar:
            id = .typeOfIr(it.type)

        case .Vector:
            id = .typeOfIr(vectorTypeOf(it.type, it.count))

        case .Array:
            let element   = .typeOf(it.element, isPlain)
            let given     = [element, words.uint(Swag.max(it.count, 1))]
            let op: SpvOp = it.count == 0 ? .TypeRuntimeArray : .TypeArray
            id = words.newType(op, given[0 until it.count == 0 ? 1_u64 : 2])
            if not isPlain
            {
                words.decorate(id, .ArrayStride, [it.stride])
            }

        case .Structure:
            var members: Array!{u32}
            for ref member in .module!.device.membersOf(ref it)
            {
                if isPlain or .canDeclare(member.layout)
                {
                    members.add(.typeOf(member.layout, isPlain))
                }
            }

            id = words.newType(.TypeStruct, members.toSlice())
            var place = 0_u32
            for ref member in .module.device.membersOf(ref it)
            {
                if not isPlain and .canDeclare(member.layout)
                {
                    words.decorateMember(id, place, .Offset, [member.offset])
                    place += 1
                }
            }
        }

        if isPlain
        {
            .plains[layout] = id
        }
        else
        {
            .types[layout] = id
        }

        return id
    }
}

// ------------------------------------------------------------------------------------------------
// Accesses
private impl SpirvMemory
{
    // Returns the variable that a table of descriptors gives with elements of layout `layout`.
    mtd viewOf(table, layout: u32)->u32
    {
        return .resourceView(.module!.device.resources[table], layout)
    }

    mtd resourceView(resource: IrResource, layout: u32)->u32
    {
        for view, i in .views where view.kind == resource.kind and
                                    view.set == resource.set and
                                    view.binding == resource.binding and
                                    view.layout == layout
        {
            return cast(u32, i)
        }

        let words = unwrap .words
        var view  = ResourceView{kind: resource.kind, set: resource.set, binding: resource.binding, layout: layout}
        view.list  = .addLayout(IrLayout{.Array, .Void, 0, .layouts[layout].size, layout, 0, 0, ""})
        view.block = words.newType(.TypeStruct, [.typeOf(view.list)])
        words.decorate(view.block, .Block)
        words.decorateMember(view.block, 0, .Offset, [0])
        words.use(.RuntimeDescriptorArray)
        view.id = words.newGlobal(.StorageBuffer, words.typeOf(.TypeRuntimeArray, [view.block]))
        words.decorate(view.id, .DescriptorSet, [resource.set])
        words.decorate(view.id, .Binding, [resource.binding])
        return addIndexed(ref .views, view)
    }

    mtd constantsId()->u32
    {
        if .constants == 0
        {
            let words   = unwrap .words
            let layout  = .shader!.layoutOf(.Constants)
            var type: u32
            if .parameterBuffer
            {
                type = words.newType(.TypeStruct, [words.uintType()])
                words.decorateMember(type, 0, .Offset, [0])
            }
            else if .constantsAsWords
            {
                let count = (.layouts[layout].size + 3) / 4
                let array = words.newType(.TypeArray, [words.uintType(), words.uint(count)])
                words.decorate(array, .ArrayStride, [4])
                type = words.newType(.TypeStruct, [array])
                words.decorateMember(type, 0, .Offset, [0])
            }
            else
            {
                type = .typeOf(layout)
            }

            words.decorate(type, .Block)
            .constants = words.newGlobal(.PushConstant, type)
        }

        return .constants
    }

    // A runtime array of buffer elements must preserve the host stride as well as member offsets.
    mtd const validBufferElement(layout: u32)->bool
    {
        return .layouts[layout].size % .blockAlignment(layout) == 0 and .validBlockLayout(layout)
    }

    // Checks a typed block against Vulkan's relaxed layout rules. A vector member can start at
    // scalar alignment when it fits inside one 16-byte region. Arrays and structures still need
    // their base alignment, including each array stride.
    mtd const validBlockLayout(layout: u32, at: u64 = 0)->bool
    {
        let it = .layouts[layout]
        if not .canDeclare(layout) or it.kind == .Ray
        {
            return false
        }

        switch it.kind
        {
        case .Vector:
            let width = sizeOf(it.type)
            return at % width == 0 and (it.size <= 16 ? at % 16 + it.size <= 16 : at % 16 == 0)

        case .Array:
            let alignment = .blockAlignment(it.element)
            return at % alignment == 0 and it.stride % alignment == 0 and .validBlockLayout(it.element, at)

        case .Structure:
            if at % .blockAlignment(layout) != 0
            {
                return false
            }

            for ref member in .module!.device.membersOf(ref it)
            {
                if .canDeclare(member.layout) and not .validBlockLayout(member.layout, at + member.offset)
                {
                    return false
                }
            }

        default:
            return at % .blockAlignment(layout) == 0
        }

        return true
    }

    mtd const blockAlignment(layout: u32)->u32
    {
        let it = .layouts[layout]
        switch it.kind
        {
        case .Vector:
            return sizeOf(it.type) * (it.count == 2 ? 2 : 4)
        case .Array:
            return .blockAlignment(it.element)
        case .Structure:
            var alignment = 4_u32
            for ref member in .module!.device.membersOf(ref it)
            {
                if .canDeclare(member.layout)
                {
                    alignment = Math.max(alignment, .blockAlignment(member.layout))
                }
            }

            return alignment
        default:
            return Math.max(sizeOf(it.type), 4)
        }
    }

    // Returns the variable of the workgroup that a table gives.
    mtd groupId(table: u32)->u32
    {
        if .groupIds[table] == 0
        {
            .groupIds[table] = .words!.newGlobal(.Workgroup, .typeOf(.module!.device.resources[table].layout, isPlain: true))
        }

        return .groupIds[table]
    }

    // Follows the types from the variable to the value of type `type` that is at a place.
    mtd findPath(place: SpirvPlace, type: IrType)->AccessPath
    {
        switch place.root
        {
        case .Constants:
            return .followPath(.shader!.layoutOf(.Constants), place, type, false)

        case .Input, .Output, .Payload:
            return .followPath(.shader!.parameters[place.index].layout, place, type, true)

        case .Slot:
            return .followPath(.slotTypes[place.index], place, type, true)

        case .Workgroup:
            return .followPath(.module!.device.resources[place.index].layout, place, type, true)

        case .Resource:
            let layout = .module!.device.resources[place.index].layout
            return .validBufferElement(layout) ? .followPath(.views[.viewOf(place.index, layout)].list, place, type, false) : {}

        default:
            return {}
        }
    }

    mtd followPath(start: u32, place: SpirvPlace, type: IrType, isPlain: bool)->AccessPath
    {
        var path: AccessPath
        var layout = .layouts[start]
        var offset = place.offset
        var terms  = place.terms
        var left   = cast(u32, place.termCount)
        let size   = sizeOf(type)
        while path.count < MaxSteps
        {
            let step = ref path.steps[path.count]
            if layout.kind != .Array and left == 0 and offset >= layout.size
            {
                path.isGap = true
                return path
            }

            switch layout.kind
            {
            case .Ray:
                return path

            case .Scalar:
                path.isFound = left == 0 and offset == 0 and sizeOf(layout.type) == size and not hasLanes(type)
                path.leaf    = layout.type
                return path

            case .Vector:
                if hasLanes(type)
                {
                    path.isFound = left == 0 and offset % 4 == 0 and offset >= 0 and offset + size <= layout.size
                    path.leaf    = vectorTypeOf(layout.type, layout.count)
                    path.lane    = path.isFound ? cast(u32, offset / 4) : 0_u32
                    return path
                }

                .divide(step, ref offset, ref terms, ref left, 4)
                path.count   += 1
                path.isFound = left == 0 and offset == 0 and size == 4
                path.leaf    = layout.type
                return path

            case .Array:
                if layout.stride == 0
                {
                    return path
                }

                .divide(step, ref offset, ref terms, ref left, layout.stride)
                path.count += 1
                layout     = .layouts[layout.element]

            case .Structure:
                var found    = NoValue
                var index    = 0_u32
                var isHidden = false
                for ref member in .module!.device.membersOf(ref layout)
                {
                    let isDeclared = isPlain or .canDeclare(member.layout)
                    let isThere    = offset >= member.offset and offset < member.offset + .layouts[member.layout].size
                    isHidden = isHidden or isThere
                    if isDeclared and isThere
                    {
                        found         = member.layout
                        step.constant = index
                        offset        -= member.offset
                        break
                    }

                    index += isDeclared ? 1_u32 : 0
                }

                if found == NoValue
                {
                    path.isGap = left == 0 and not isHidden
                    return path
                }

                path.count += 1
                layout     = .layouts[found]
            }
        }

        return path
    }

    // Tells whether a place moves by whole elements of `stride` bytes. `step` is then the index, and `offset` what is left.
    mtd isMultiple(place: SpirvPlace, stride: s64, step: *AccessStep, offset: *s64)->bool
    {
        var terms = place.terms
        var left  = cast(u32, place.termCount)
        .divide(step, offset, ref terms, ref left, stride)
        return left == 0
    }

    // Takes from an offset the index of an element of `stride` bytes.
    mtd divide(step: *AccessStep, offset: *s64, terms: *[MaxPlaceTerms] PlaceTerm, count: *u32, stride: s64)
    {
        let rest = ((deref offset % stride) + stride) % stride
        step.constant = cast #wrap(u32, (deref offset - rest) / stride)
        deref offset  = rest
        var kept = 0_u32
        for i in deref count
        {
            let term = (deref terms)[i]
            if term.scale % stride == 0
            {
                step.terms[step.count] = {term.id, term.scale / stride}
                step.count += 1
            }
            else
            {
                (deref terms)[kept] = term
                kept += 1
            }
        }

        deref count = kept
    }

    // Writes the pointer to what a path leads to.
    mtd point(place: SpirvPlace, path: *const AccessPath, count, type: u32, isWritten = false)->u32
    {
        let words     = unwrap .words
        var base      = 0_u32
        var from      = SpvStorage.Function
        var given: Array!{u32}
        var isUniform = true
        switch place.root
        {
        case .Constants:
            from = .PushConstant
            base = .constantsId()

        case .Slot:
            base = .slotIds[place.index]

        case .Workgroup:
            from = .Workgroup
            base = .groupId(place.index)

        case .Payload:
            from = .TaskPayload
            base = .payloadId()

        case .Input, .Output:
            return .pointField(place, path, count, type)

        default:
            let view = ref .views[.viewOf(place.index, .module!.device.resources[place.index].layout)]
            from           = .StorageBuffer
            base           = view.id
            view.isWritten = view.isWritten or isWritten
            isUniform      = place.isUniform
            given.add(place.descriptor)
            given.add(words.uint(0))
        }

        for i in count
        {
            given.add(.indexOf(path.steps[i]))
        }

        return .chain(from, base, given.toSlice(), type, isUniform)
    }

    // Does the same for an input or an output, whose fields are variables of their own.
    mtd pointField(place: SpirvPlace, path: *const AccessPath, count, type: u32)->u32
    {
        let words     = unwrap .words
        let parameter = .shader!.parameters[place.index]

        // What a mesh gives is an array for each field.
        let isMany  = parameter.memory > .Payload
        let start   = isMany ? .layouts[parameter.layout].element : parameter.layout
        let layout  = .layouts[start]
        let isWhole = layout.kind != .Structure
        let at      = isMany ? 1_u32 : 0
        if isMany and count < (isWhole ? 1_u32 : 2)
        {
            .refuse("an access to several vertices at once")
            return words.constantOf(.ConstantNull, words.pointerType(.Output, type))
        }

        let member = isWhole ? 0_u32 : path.steps[at].constant
        let field  = isWhole ? start : .module!.device.members[layout.first + member].layout
        let role   = .module!.device.fields[parameter.first + member].role
        if parameter.memory == .Inputs and .shader.stage == .Fragment and not hasLocation(role)
        {
            .refuse("the position of a vertex in a fragment, where 'Shader.fragmentPosition' gives the one of the fragment")
        }

        var held = .typeOf(field, isPlain: true)
        var given: Array!{u32}
        if isMany
        {
            held = words.typeOf(.TypeArray, [held, words.uint(.layouts[parameter.layout].count)])
            given.add(.indexOf(path.steps[0]))
        }

        let id = .stage!.fieldId(parameter, member, held)
        for i in at + (isWhole ? 0_u32 : 1) until count
        {
            given.add(.indexOf(path.steps[i]))
        }

        return given.isEmpty() ? id : .chain(parameter.memory == .Inputs ? .Input : .Output, id, given.toSlice(), type, true)
    }

    mtd chain(storage: SpvStorage, base: u32, indexes: [..] const u32, type: u32, isUniform: bool)->u32
    {
        let words = unwrap .words
        var given: Array!{u32} = [base]
        given.add(indexes)
        let id = words.compute(.AccessChain, words.pointerType(storage, type), given.toSlice())
        if not isUniform
        {
            words.use(.ShaderNonUniform)
            words.use(.StorageBufferArrayNonUniformIndexing)
            words.decorate(id, .NonUniform)
        }

        return id
    }

    // Writes the pointer to a word of a buffer or of a stack variable whose types do not lead there.
    mtd pointWord(place: SpirvPlace, isWritten = false)->u32
    {
        if place.root != .Resource
        {
            .refuse("an access to a variable or to push constants that does not follow their types")
            return .words!.constantOf(.ConstantNull, .words.pointerType(.Function, .words.uintType()))
        }

        .wordAccesses += 1
        let words = unwrap .words
        let view  = ref .views[.viewOf(place.index, .wordLayout())]
        view.isWritten = view.isWritten or isWritten
        let id    = view.id
        let index = .wordOf(place)
        return .chain(.StorageBuffer, id, [place.descriptor, words.uint(0), index], words.uintType(), place.isUniform)
    }

    // Returns the index of the word at a place.
    mtd wordOf(place: SpirvPlace)->u32
    {
        var offset = place.offset
        var step: AccessStep
        if .isMultiple(place, 4, ref step, ref offset)
        {
            return .indexOf(step)
        }

        let words = unwrap .words
        return words.compute(.ShiftRightLogical, words.uintType(), [.byteOf(place), words.uint(2)])
    }

    // Returns the offset of a place in bytes.
    mtd byteOf(place: SpirvPlace)->u32
    {
        return .indexOf(AccessStep{cast #wrap(u32, place.offset), place.termCount, place.terms})
    }

    // Returns the id of an index, computed once in a block.
    mtd indexOf(step: AccessStep)->u32
        where ends .words.code
    {
        let words = unwrap .words
        if step.count == 0
        {
            return words.uint(step.constant)
        }

        // The members of an element often have their own constants for the same terms.
        if step.constant != 0
        {
            var rest = step
            rest.constant = 0
            return words.compute(.IAdd, words.uintType(), [.indexOf(rest), words.uint(step.constant)])
        }

        for ref known in .indexes where known.step == step
        {
            return known.id
        }

        let type = words.uintType()
        var sum  = 0_u32
        for i in step.count
        {
            let term = step.terms[i]
            var part = term.id
            if term.scale == -1 and sum != 0
            {
                sum = words.compute(.ISub, type, [sum, part])
                continue
            }

            if term.scale > 0 and isPowerOfTwo(cast(u64, term.scale)) and term.scale != 1
            {
                part = words.compute(.ShiftLeftLogical, type, [part, words.uint(cast(u32, Math.trailingZeros(cast(u64, term.scale))))])
            }
            else if term.scale != 1
            {
                part = words.compute(.IMul, type, [part, words.uint(cast #wrap(u32, term.scale))])
            }

            sum = sum == 0 ? part : words.compute(.IAdd, type, [sum, part])
        }

        .indexes.add(KnownIndex{step, sum})
        return sum
    }

    // Takes a value of type `type` out of what was read at the end of a path.
    mtd fromLeaf(id: u32, path: *const AccessPath, type: IrType)->u32
    {
        let words = unwrap .words
        let count = laneCount(type)
        let lane  = laneOf(path.leaf)
        var value = id
        if count != laneCount(path.leaf)
        {
            var given: Array!{u32} = [id, id]
            for i in count
            {
                given.add(path.lane + i)
            }

            value = words.compute(.VectorShuffle, .typeOfIr(vectorTypeOf(lane, count)), given.toSlice())
        }

        return lane == laneOf(type) ? value : words.compute(.Bitcast, .typeOfIr(type), [value])
    }

    // Reads a number of 8 or 16 bits in the word that holds it.
    mtd loadNarrow(place: SpirvPlace, type: IrType)->u32
    {
        let words = unwrap .words
        let uint  = words.uintType()
        let word  = .loadWord(place)
        let mask  = words.uint(type == .I8 ? 0xFF_u32 : 0xFFFF)
        if place.termCount == 0
        {
            let start = cast(u32, cast #bit(u64, place.offset) & 3) * 8
            let bits  = start == 0 ? word : words.compute(.ShiftRightLogical, uint, [word, words.uint(start)])
            return words.compute(.BitwiseAnd, uint, [bits, mask])
        }

        let byte  = words.compute(.BitwiseAnd, uint, [.byteOf(place), words.uint(3)])
        let shift = words.compute(.ShiftLeftLogical, uint, [byte, words.uint(3)])
        let moved = words.compute(.ShiftRightLogical, uint, [word, shift])
        return words.compute(.BitwiseAnd, uint, [moved, mask])
    }

    // Reads the word around a place.
    mtd loadWord(place: SpirvPlace)->u32
    {
        let words = unwrap .words
        if place.root == .Constants and .constantsAsWords
        {
            if .parameterBuffer
            {
                // Keep the index calculation in logical host bytes, including any padding.
                let pointer = .chain(.PushConstant, .constantsId(), [words.uint(0)], words.uintType(), true)
                let index   = words.compute(.Load, words.uintType(), [pointer])
                let view    = .resourceView({kind: .ReadBuffer, set: 0, binding: 2}, .wordLayout())
                let address = .chain(.StorageBuffer, .views[view].id, [index, words.uint(0), .wordOf(place)], words.uintType(), true)
                return words.compute(.Load, words.uintType(), [address])
            }

            let pointer = .chain(.PushConstant, .constantsId(), [words.uint(0), .wordOf(place)], words.uintType(), true)
            return words.compute(.Load, words.uintType(), [pointer])
        }

        if place.root != .Specialization
        {
            return words.compute(.Load, words.uintType(), [.pointWord(place)])
        }

        if place.termCount == 0
        {
            let index = cast #bit(u64, place.offset) / 4
            if index < .choices.count
            {
                return .choiceAt(cast(u32, index))
            }

            .refuse("a read out of its specialization")
            return words.uint(0)
        }

        // An index that only the device knows reads a list of all of them.
        if .choiceList == 0
        {
            for i in .choices.count
            {
                discard .choiceAt(cast(u32, i))
            }

            let list = words.typeOf(.TypeArray, [words.uintType(), words.uint(cast(u32, .choices.count))])
            .choiceList = words.newGlobal(.Private, list, words.constantOf(.SpecConstantComposite, list, .choices.toSlice()))
        }

        let pointer = .chain(.Private, .choiceList, [.wordOf(place)], words.uintType(), true)
        return words.compute(.Load, words.uintType(), [pointer])
    }

    // Returns the constant of a word of the specialization.
    mtd choiceAt(index: u32)->u32
    {
        if .choices[index] == 0
        {
            .choices[index] = .words!.newChoice(index)
        }

        return .choices[index]
    }

    // Reads the data of the module, which is known unless an index is not.
    mtd loadData(place: SpirvPlace, type: IrType)->u32
        where ends .failure
        where ends .words.code
    {
        let words = unwrap .words
        let data  = ref .module!.data
        if place.termCount == 0
        {
            var bits: [4] u32
            if place.offset < 0 or cast(u64, place.offset) + sizeOf(type) > data.count
            {
                .refuse("a read out of the constants")
                return words.uint(0)
            }

            let offset = cast(u64, place.offset)
            let bytes  = Slice.asMutableBytes(bits)
            let count  = Math.min(bytes.count, sizeOf(type))
            Slice.copy(bytes[until count], data.toSlice()[offset until offset + count])
            return .constant(type, bits)
        }

        if hasLanes(type)
        {
            var lanes: Array!{u32}
            for i in laneCount(type)
            {
                var part = place
                part.offset += i * 4
                lanes.add(.loadData(part, laneOf(type)))
            }

            return words.compute(.CompositeConstruct, .typeOfIr(type), lanes.toSlice())
        }

        if type != .F32 and type != .I32
        {
            .refuse("a table of constants with something else than numbers of 32 bits")
            return words.uint(0)
        }

        let table = .tableAt(cast(u64, place.offset), type)
        if not table
        {
            .refuse("a table whose size is not known")
            return words.uint(0)
        }

        var part = place
        part.offset -= cast(s64, table.offset)
        let id      = table.id
        let pointer = .chain(.Private, id, [.wordOf(part)], .typeOfIr(type), true)
        return words.compute(.Load, .typeOfIr(type), [pointer])
    }

    // Returns the variable that holds the constant around `offset` as numbers of type `lane`, or null.
    mtd tableAt(offset: u64, lane: IrType)->maybe *DataTable
    {
        for ref table in .tables where table.lane == lane and offset - #wrap table.offset < table.size
        {
            return table
        }

        for variable in .module!.variables where offset - #wrap variable.offset < variable.size
        {
            let words = unwrap .words
            let count = (variable.size - 1) / 4
            let type  = .typeOfIr(lane)
            let list  = words.typeOf(.TypeArray, [type, words.uint(cast(u32, count))])
            var values: Array!{u32}
            for i in count
            {
                let bits = Math.readLittleEndian!{u32}(.module.data.toSlice(), variable.offset + i * 4)
                values.add(words.constantOf(.Constant, type, [bits]))
            }

            let content = words.constantOf(.ConstantComposite, list, values.toSlice())
            .tables.add(DataTable{variable.offset, variable.size, lane, words.newGlobal(.Private, list, content)})
            return .tables.backPtr()
        }

        return null
    }
}
