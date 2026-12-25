#global internal

using Core

// Builds the words of one SPIR-V module.
//
// The sections of a module have a fixed order, so each one is a list of its own until the end. A type or a constant
// is written once, whatever the number of requests.
struct SpirvWords
{
    lastId: u32             // Highest id given so far
    code:   Array!{u32}     // Functions

    private
    {
        capabilities: Array!{SpvCapability}
        entry:        Array!{u32}     // Entry points and execution modes
        names:        Array!{u32}
        decorations:  Array!{u32}
        globals:      Array!{u32}     // Types, constants and variables
        inputs:       Array!{u32}     // Variables that the entry point uses
        extended:     u32             // Id of `GLSL.std.450`, once used
        known:        HashTable!{u64, u32}     // Place in `globals` of each type and constant, by the hash of its words
        chained:      Array!{Known}
    }
}

// Links the instructions of `globals` whose words have the same hash.
private struct Known
{
    first: u32     // Place of the instruction in `globals`
    next:  u32     // One plus the index of the next one, or zero
}

private const GlslLibrary = "GLSL.std.450"

impl SpirvWords
{
    // Makes an empty module, and keeps the storage.
    mtd clear()
    {
        .lastId   = 0
        .extended = 0
        .code.clear()
        .capabilities.clear()
        .entry.clear()
        .names.clear()
        .decorations.clear()
        .globals.clear()
        .inputs.clear()
        .known.clear()
        .chained.clear()
        .use(.Shader)
    }

    mtd newId()->u32
    {
        .lastId += 1
        return .lastId
    }

    mtd use(capability: SpvCapability)
    {
        if not .capabilities.contains(capability)
        {
            .capabilities.add(capability)
        }
    }

    // Returns the library of the functions on numbers.
    mtd library()->u32
    {
        if .extended == 0
        {
            .extended = .newId()
        }

        return .extended
    }

    // --------------------------------------------------------------------------------------------
    // Types and constants

    // Returns the id of the type that `op` makes from `operands`.
    mtd typeOf(op: SpvOp, operands: [..] const u32 = [])->u32 => .shared(op, 0, operands)

    // Returns the id of the constant of type `type` that `op` makes from `operands`.
    mtd constantOf(op: SpvOp, type: u32, operands: [..] const u32 = [])->u32 => .shared(op, type, operands)

    mtd uintType()->u32         => .typeOf(.TypeInt, [32, 0])
    mtd floatType()->u32        => .typeOf(.TypeFloat, [32])
    mtd boolType()->u32         => .typeOf(.TypeBool)
    mtd vectorType(lane, count: u32)->u32 => count == 1 ? lane : .typeOf(.TypeVector, [lane, count])
    mtd pointerType(storage: SpvStorage, type: u32)->u32 => .typeOf(.TypePointer, [cast(u32, storage), type])
    mtd uint(value: u32)->u32   => .constantOf(.Constant, .uintType(), [value])
    mtd truth(value: bool)->u32 => .constantOf(value ? .ConstantTrue : .ConstantFalse, .boolType())

    // Returns the constant whose `count` lanes are `lane`, of type `type`.
    mtd repeated(type, lane, count: u32)->u32
    {
        if count == 1
        {
            return lane
        }

        let lanes = [lane, lane, lane, lane]
        return .constantOf(.ConstantComposite, type, lanes[0 until count])
    }

    // --------------------------------------------------------------------------------------------
    // Declarations

    // Makes a type that is not the same as another one of the same words, since the decorations differ.
    mtd newType(op: SpvOp, operands: [..] const u32)->u32
    {
        let id = .newId()
        .globals.add(headOf(op, operands.count + 2))
        .globals.add(id)
        .globals.add(operands)
        return id
    }

    // Declares a number of 32 bits that the program gives when it makes a pipeline, and that is zero otherwise.
    mtd newChoice(index: u32)->u32
    {
        let type = .uintType()
        let id   = .newId()
        .globals.add([headOf(.SpecConstant, 4), type, id, 0])
        .decorate(id, .SpecId, [index])
        return id
    }

    // Declares a variable of the module, which the entry point uses.
    mtd newGlobal(storage: SpvStorage, type: u32, initializer: u32 = 0)->u32
    {
        let pointer = .pointerType(storage, type)
        let id      = .newId()
        .globals.add([headOf(.Variable, initializer != 0 ? 5_u64 : 4), pointer, id, cast(u32, storage)])
        if initializer != 0
        {
            .globals.add(initializer)
        }

        .inputs.add(id)
        return id
    }

    mtd decorate(id: u32, decoration: SpvDecoration, operands: [..] const u32 = [])
    {
        .decorations.add([headOf(.Decorate, operands.count + 3), id, cast(u32, decoration)])
        .decorations.add(operands)
    }

    mtd decorateMember(id, member: u32, decoration: SpvDecoration, operands: [..] const u32 = [])
    {
        .decorations.add([headOf(.MemberDecorate, operands.count + 4), id, member, cast(u32, decoration)])
        .decorations.add(operands)
    }

    mtd nameId(id: u32, name: string)
    {
        let words = textWords(name)
        .names.add([headOf(.Name, words.count + 2), id])
        .names.add(words.toSlice())
    }

    mtd nameMember(id, member: u32, name: string)
    {
        let words = textWords(name)
        .names.add([headOf(.MemberName, words.count + 3), id, member])
        .names.add(words.toSlice())
    }

    // Declares the entry point `function`, once the variables that it uses are.
    mtd declareEntry(function: u32, name: string, model: SpvModel)
    {
        let words = textWords(name)
        .entry.add([headOf(.EntryPoint, words.count + .inputs.count + 3), cast(u32, model), function])
        .entry.add(words.toSlice())
        .entry.add(.inputs.toSlice())
    }

    // Tells how an entry point that was declared runs.
    mtd execute(function: u32, mode: SpvMode, operands: [..] const u32 = [])
    {
        .entry.add([headOf(.ExecutionMode, operands.count + 3), function, cast(u32, mode)])
        .entry.add(operands)
    }

    // --------------------------------------------------------------------------------------------
    // Instructions

    // Adds an instruction without a result.
    mtd emit(op: SpvOp, operands: [..] const u32 = [])
    {
        .code.add(headOf(op, operands.count + 1))
        .code.add(operands)
    }

    // Adds an instruction that gives a value of type `type`, and returns its id.
    mtd compute(op: SpvOp, type: u32, operands: [..] const u32)->u32
    {
        let id = .newId()
        .computeAs(id, op, type, operands)
        return id
    }

    // Gives the vector of type `type` whose lanes are all `lane`.
    mtd spread(type, lane, count: u32)->u32
    {
        let lanes = [lane, lane, lane, lane]
        return .compute(.CompositeConstruct, type, lanes[0 until count])
    }

    mtd computeAs(id: u32, op: SpvOp, type: u32, operands: [..] const u32)
    {
        .code.add([headOf(op, operands.count + 3), type, id])
        .code.add(operands)
    }

    // Calls a function of the library.
    mtd extend(ext: SpvExt, type: u32, operands: [..] const u32)->u32
    {
        let library = .library()
        let id      = .newId()
        .code.add([headOf(.ExtInst, operands.count + 5), type, id, library, cast(u32, ext)])
        .code.add(operands)
        return id
    }

    // --------------------------------------------------------------------------------------------
    // Result

    // Returns the whole module.
    mtd const finish()->Array!{u32}
    {
        const Generator = 0_u32
        var result: #returntype
        result.add([SpvMagic, SpvVersion, Generator, .lastId + 1, 0])
        for it in .capabilities
        {
            result.add([headOf(.Capability, 2), cast(u32, it)])
        }

        for it in [(SpvCapability.RayQuery, "SPV_KHR_ray_query"), (.MeshShading, "SPV_EXT_mesh_shader")] where .capabilities.contains(it.item0)
        {
            let words = textWords(it.item1)
            result.add(headOf(.Extension, words.count + 1))
            result.add(words.toSlice())
        }

        if .extended != 0
        {
            let words = textWords(GlslLibrary)
            result.add([headOf(.ExtInstImport, words.count + 2), .extended])
            result.add(words.toSlice())
        }

        // Logical addresses, with the memory model of GLSL.
        result.add([headOf(.MemoryModel, 3), 0, 1])
        for part in [ref .entry, ref .names, ref .decorations, ref .globals, ref .code]
        {
            result.add(part.toSlice())
        }

        return result
    }
}

private impl SpirvWords
{
    // Returns the instruction of `globals` with these words, or adds it.
    mtd shared(op: SpvOp, type: u32, operands: [..] const u32)->u32
    {
        var hash = cast(u64, op) << 32 | type
        for word in operands
        {
            hash = (hash ^ word) * #wrap 0x9E37_79B9_7F4A_7C15
            hash ^= hash >> 29
        }

        let head  = headOf(op, operands.count + (type != 0 ? 3_u64 : 2))
        let place = .known.tryFind(hash)
        let first = place ? place.value : 0_u32
        var at    = first
        while at != 0
        {
            let known = .chained[at - 1]
            let words = .globals.storage() + known.first
            let start = type != 0 ? 3_u64 : 2
            if words[0] == head and (type == 0 or words[1] == type) and areSame(words + start, operands)
            {
                return words[start - 1]
            }

            at = known.next
        }

        .chained.add(Known{first: cast(u32, .globals.count), next: first})
        discard .known.add(hash, cast(u32, .chained.count))
        let id = .newId()
        .globals.add(head)
        if type != 0
        {
            .globals.add(type)
        }

        .globals.add(id)
        .globals.add(operands)
        return id
    }
}

private func areSame(words: [*] const u32, operands: [..] const u32)->bool
{
    for word, i in operands where words[i] != word
    {
        return false
    }

    return true
}

// Returns the first word of an instruction of `count` words.
private func headOf(op: SpvOp, count: u64)->u32 => cast(u32, count) << 16 | cast(u32, op)

// Returns the words of a text, which ends with a zero.
private func textWords(text: string)->Array!{u32}
{
    var result: #returntype
    result.resize(text.count / 4 + 1)
    Swag.memcpy(cast(*u8, result.storage()), cast(*const u8, text), text.count)
    return result
}
