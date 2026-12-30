#global #[Swag.StrictSafety]
#global namespace SoftGpu.Spirv

using Swag, Core

// A SPIR-V module that cannot be decoded or executed.
public struct SpirvError
{
    public using base: Swag.BaseError     // Carries the message, which names the unsupported opcode or feature.
}

// Marks the id of a decoration target that is not a struct member.
const WholeId = Swag.U32.Max

// Kind of the thing an id names.
enum IdKind: u8
{
    None
    Type
    Value
    Function
    Label
}

// What the decoder knows about an id.
struct IdInfo
{
    kind:       IdKind
    type:       u32 = NoValue     // Type index (the type itself for a type id, the type of a value otherwise).
    slot:       u32 = NoValue     // First word of the value in the invocation memory.
    constant:   bool     // A scalar or vector constant whose first word is `cv`.
    cv:         u32
    ptrStatic:  bool     // A pointer whose value is known when decoding.
    ptrW0:      u32
    ptrW1:      u32
    descVar:    u32 = NoValue     // Resource variable of a descriptor pointer.
    descArray:  bool              // A pointer to the whole array of a descriptor array variable.
    mStride:    u32               // Matrix stride of the explicit layout reached by a pointer.
    mRow:       bool              // Row-major matrix of the explicit layout reached by a pointer.
    index:      u32 = NoValue     // Function index, or code position of a label.
    isConst:    bool              // The words of the value are constants of the template.
    base:       u32 = NoValue     // Variable that a pointer designates, or `NoValue` when unknown.
    varEscaped: bool              // The address of a variable is passed to a function.
    aliasVar:   u32 = NoValue     // Variable whose words a forwarded value reads, `NoValue` for a plain value.
    validOrd:   u32               // Position from which a forwarded value equals the words it reads.
    fnStamp:    u32 = NoValue     // Function whose body defines the value.
    defBlock:   u32               // Block that defines the value.
    lastUse:    u32               // Position of the last instruction that mentions the value.
    escapes:    bool              // The value is mentioned outside its block or by a phi.
    phi:        bool              // A phi or a parameter: its words change at block entry or call.
    uses:       u32               // Number of mentions of the value in its block.
    retarget:   bool              // The value is only stored to a variable, which its instruction writes directly.
    defPos:     u32 = NoValue     // Code position of the instructions that define the value, when they can write elsewhere.
    defEnd:     u32
    defAt:      u32      // Word position of the SPIR-V instruction that defines the value.
    defCopies:  bool     // The definition is a run of copies, otherwise one instruction that writes its first operand.
}

// Decodes a SPIR-V module into the form that the interpreter runs.
//
// The decoder lives only while a [[Gpu.SoftGpu.Spirv.Module]] is being parsed.
struct Decoder
{
    words:         [..] const u32
    #[Swag.View]
    mod:           *Module
    ids:           Array!{IdInfo}
    decos:         Array!{Deco}
    decoHead:      Array!{u32}
    glslSet:       u32 = NoValue
    entries:       Array!{EntryDecl}
    functionAt:    Array!{u32}     // Word offset of each OpFunction.
    analysis:      FunctionAnalysis
    phis:          Array!{PhiInfo}
    phiOps:        Array!{u32}
    patches:       Array!{Patch}
    callPatches:   Array!{CallPatch}
    mergeStack:    Array!{u32}
    specWords:     Array!{u32}     // The instruction of the `OpSpecConstantOp` being declared.
    curLabel:      u32
    curFunction:   u32
    curOrd:        u32     // Position of the instruction being emitted in its function.
    laneLayout:    LaneLayout
    sharedTop:     u32
    usesDiscard:   bool
    curAt:         u32     // Word position of the instruction being emitted.
    curSite:       u32 = NoValue     // Its site in a checked module, once a check names it.
    curLine:       u32
    physical:      bool     // The module has pointers by device address, see physical.swg.
    curFile:       u32 = NoValue
    firstLoop:     u32      // Position in `Module.loops` of the first loop of the function being emitted.
    loopSlots:     u32      // Counters of its loops.
    typed:         bool     // The module declares types of 8, 16 or 64 bits, see typed.swg.
    widened:       bool     // The operands of the instruction being emitted moved to 32-bit words, see half.swg.
}

// Reads a nul-terminated string of an instruction and returns its length in words.
func readInstructionString(words: [..] const u32, at, end: u32, text: *String)->u32
    where ends text.buffer
    where text.buffer apart from words
{
    var index = at
    var done  = false
    while index < end and not done
    {
        let value = words[index]
        for byte in 4
        {
            let c = cast(u8, (value >> (byte * 8)) & 0xFF)
            if c == 0
            {
                done = true
                break
            }

            text.append(c)
        }

        index += 1
    }

    return index - at
}

impl Decoder
{
    // Returns the word at `index` of the instruction starting at `at`.
    #[Swag.Inline]
    mtd const word(at, index: u32)->u32 => .words[at + index]

    // Returns the type record of a type index.
    #[Swag.Inline]
    mtd const typeOf(index: u32)->*const TypeInfo
        where result from .mod.types
    {
        return ref .mod.types[index]
    }

    // Returns the number of words of the value of a type id.
    mtd const wordsOfType(typeId: u32)->u32 => .mod.types[.ids[typeId].type].words

    // Returns the number of words of a value id.
    mtd const wordsOfValue(valueId: u32)->u32 => .mod.types[.ids[valueId].type].words

    // Returns the first slot of a value id.
    #[Swag.Inline]
    mtd const slotOf(valueId: u32)->u32 => .ids[valueId].slot

    // Returns the first slot of the value that word `index` of the instruction at `at` names.
    #[Swag.Inline]
    mtd const operand(at, index: u32)->u32 => .slotOf(.word(at, index))

    // Returns the number of words of the value that word `index` of the instruction at `at` names.
    mtd const operandWords(at, index: u32)->u32 => .wordsOfValue(.word(at, index))

    // Reserves words in the invocation memory and returns the first one.
    mtd alloc(count: u32)->u32
        where ends any Module.template
    {
        let slot = cast(u32, .mod.template.count)
        .mod.template.resize(.mod.template.count + count)
        return slot
    }

    // Defines the value of an instruction result and reserves its words.
    mtd defineValue(typeId, id: u32)
        where ends any Module.template
    {
        let type = .ids[typeId].type
        .ids[id].kind = .Value
        .ids[id].type = type
        .ids[id].slot = .alloc(.typeOf(type).words)
    }

    // Appends one word of code.
    #[Swag.Inline]
    mtd emit(value: u32)
        where ends .mod.code
    {
        .mod.code.add(value)
    }

    // Returns the site of the instruction being emitted.
    mtd site()->u32
        where ends .mod.sites
    {
        if .curSite == NoValue
        {
            let opcode = .words[.curAt] & 0xFFFF
            .curSite = cast(u32, .mod.sites.count)
            .mod.sites.add({opcode, opcode == cast(u32, SpvOp.ExtInst) ? .word(.curAt, 4) : 0, .curLine, .curFile})
        }

        return .curSite
    }

    // Appends an operation of the decoded program, after its check in a checked module.
    #[Swag.Inline]
    mtd op(value: Ins)
        where ends .mod.code
        where ends .mod.sites
    {
        if value == Ins.Atomic64 or (value >= Ins.AtomicAdd and value <= Ins.AtomicDec)
        {
            .mod.atomics = true
            .emit(cast(u32, Ins.InOrder))
        }

        if .mod.checked
        {
            .emit(cast(u32, Ins.Check))
            .emit(.site())
        }

        .mod.code.add(cast(u32, value))
    }

    // Appends an operation and its operands.
    mtd emitIns(ins: Ins, operands: [..] const u32)
        where ends .mod.code
        where ends .mod.sites
    {
        .op(ins)
        for value in operands
        {
            .emit(value)
        }
    }

    // Emits a copy of words, in its short form for one word.
    mtd emitCopy(dst, src, words: u32)
        where ends any Module.code
        where ends any Module.sites
    {
        if words == 1
        {
            .emitIns(.Copy1, [dst, src])
        }
        else if words != 0
        {
            .emitIns(.Copy, [dst, src, words])
        }
    }

    // Marks words of the initial memory as holding no value, in a checked module.
    mtd markUnset(first, count: u32)
        where ends any Module.unset
    {
        if .mod.checked
        {
            .mod.unset.resize(.mod.template.count)
            // NoValue sets every bit in the undefined mask for a word.
            let masks = .mod.unset[first until cast(u64, first) + count]
            Slice.fill(Slice.asMutableBytes(masks), 0xFF_u8)
        }
    }

    // Copies words of the initial memory.
    mtd copyTemplate(dst, src, count: u32)
        where ends any Module.unset
    {
        let dstEnd   = cast(u64, dst) + count
        let srcEnd   = cast(u64, src) + count
        let template = .mod.template.toSlice()
        Slice.copyOverlapping(template[dst until dstEnd], template[src until srcEnd])
        if .mod.checked
        {
            .mod.unset.resize(.mod.template.count)
            let unset = .mod.unset.toSlice()
            Slice.copyOverlapping(unset[dst until dstEnd], unset[src until srcEnd])
        }
    }

    // Checks an index against the number of elements of what it indexes, in a checked module.
    mtd emitIndexCheck(indexId, count: u32)
        where ends .mod.code
        where ends .mod.sites
    {
        let index = ref .ids[indexId]
        if not .mod.checked or (index.constant and index.cv < count)
        {
            return
        }

        .emit(cast(u32, Ins.CheckIndex))
        .emit(.site())
        .emit(index.slot)
        .emit(count)
    }

    // Rejects an opcode that the interpreter does not run.
    mtd unsupportedOp(opcode: SpvOp) fail
    {
        fail rejection(Format.toString("unsupported SPIR-V opcode %", spvOpName(cast(u32, opcode))))
    }

    // Validates the module header and initializes the ID tables.
    mtd prepare()->u32 fail
        where ends .ids
        where ends .decoHead
    {
        let count = cast(u32, .words.count)
        if count < 5 or .words[0] != 0x07230203
        {
            fail reject("not a SPIR-V module")
        }

        let bound = .words[3]
        .ids.resize(bound)
        .decoHead.resize(bound)
        for i in bound
        {
            .decoHead[i] = NoValue
        }

        return count
    }

    // Decodes the module after preparing its ID tables.
    mtd run(count: u32) fail
        where ends .decos
        where ends .functionAt
        where ends .mod.resets
        where ends .mod.variableEnds
        where ends .mod.files
        where ends .mod.source
        where ends .mod.unset
        where ends .mod.code
    {
        .scanDecorations(count)
        try .declareModuleScope(count)

        // First declare every function so that calls and parameters resolve, then emit them.
        for at in .functionAt
        {
            try .declareFunction(at)
        }

        for at, index in .functionAt
        {
            try .emitFunction(at, cast(u32, index))
        }

        for patch in .callPatches
        {
            .mod.code[patch.at] = .mod.functions[patch.function].entryPc
        }

        try .resolveEntryPoints()
        .laneLayout.resolveResets(cast(u32, .mod.template.count), ref .mod.variableEnds, ref .mod.resets)
        .mod.sharedWords = .sharedTop
        if .mod.checked
        {
            .mod.unset.resize(.mod.template.count)

            // A check reads the operands of the last instruction before it knows how many it has.
            for _ in 4
            {
                .emit(cast(u32, Ins.Nop))
            }
        }
    }

    // Records the decoration at word `first` of the instruction at `at`.
    mtd addDeco(at, first, member: u32)
        where ends .decos
    {
        let target = .word(at, 1)
        let value  = (.words[at] >> 16) > first + 1 ? .word(at, first + 1) : 0
        .decos.add({member, cast(SpvDeco, .word(at, first)), value, .decoHead[target]})
        .decoHead[target] = cast(u32, .decos.count) - 1
    }

    // Collects the decorations, the sources and the instruction sets, which other declarations name.
    mtd scanDecorations(count: u32)
        where ends .decos
        where ends .mod.files
        where ends .mod.source
    {
        var source: String
        var at = 5_u32
        while at < count
        {
            let first = .words[at]
            let len   = first >> 16
            switch cast(SpvOp, first & 0xFFFF)
            {
            case SpvOp.Decorate:
                .addDeco(at, 2, WholeId)

            case SpvOp.MemberDecorate:
                .addDeco(at, 3, .word(at, 2))

            case SpvOp.String:
                if .mod.checked
                {
                    var file: String
                    discard readInstructionString(.words, at + 2, at + len, ref file)
                    .ids[.word(at, 1)].index = cast(u32, .mod.files.count)
                    .mod.files.add(#move file)
                }

            case SpvOp.Source:

                // The text follows the language, its version and its file.
                if .mod.checked and len > 4 and source.isEmpty()
                {
                    .mod.sourceFile = .ids[.word(at, 3)].index
                    discard readInstructionString(.words, at + 4, at + len, ref source)
                }

            case SpvOp.SourceContinued:
                if .mod.checked
                {
                    discard readInstructionString(.words, at + 1, at + len, ref source)
                }

            case SpvOp.ExtInstImport:
                var set: String
                discard readInstructionString(.words, at + 2, at + len, ref set)
                if set == "GLSL.std.450"
                {
                    .glslSet = .word(at, 1)
                }

            default:
                break
            }

            at += len
        }

        if .mod.checked
        {
            .mod.source = #move source
        }
    }
}

public impl Module
{
    // Parses and decodes the words of a SPIR-V module.
    //
    // Parsing fails with a message that names the unsupported opcode, capability or feature, so a
    // module never fails while it runs. The modules of Vulkan shaders are decoded, whether a compiler
    // or an assembler wrote them: vertex, fragment, compute, task and mesh entry points, integers of
    // 8 to 64 bits and floats of 16 to 64 bits, their vectors, matrices, arrays and structs, the
    // GLSL.std.450 extended instructions, buffers reached by device address, the subgroup operations,
    // on subgroups of 4 invocations, and the ray queries of `GL_EXT_ray_query`.
    //
    // A `checked` module reports the undefined operations that it runs in
    // [[Gpu.SoftGpu.Spirv.Module.faults]]. Its results are the same, and it runs several times slower.
    // The other modules have no check and do not pay for them.
    func parse(words: [..] const u32, checked = false)->Module fail
    {
        var result: #returntype
        result.checked = checked
        var decoder = Decoder{words: words, mod: ref result}
        let count = try decoder.prepare()

        // The first entry of the move table is reserved: index zero means no moves.
        result.moves.add(0)
        result.moves.add(0)
        try decoder.run(count)
        return result
    }
}
