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

// A decoration of an id or of a member of a struct.
struct Deco
{
    member: u32     // Position of the member, or `WholeId`.
    kind:   SpvDeco
    value:  u32     // First operand of the decoration, zero without one.
    next:   u32     // Next decoration of the same id, or `NoValue`.
}

// Decodes a SPIR-V module into the form that the interpreter runs.
//
// The decoder lives only while a [[Gpu.SoftGpu.Spirv.Module]] is being parsed.
struct Decoder
{
    words:         [..] const u32
    mod:           *Module
    ids:           Array!{IdInfo}
    decos:         Array!{Deco}
    decoHead:      Array!{u32}
    glslSet:       u32 = NoValue
    entries:       Array!{EntryDecl}
    functionAt:    Array!{u32}     // Word offset of each OpFunction.
    hazards:       Array!{Hazard}
    stores:        Array!{StoreSite}
    spans:         Array!{Span}
    phis:          Array!{PhiInfo}
    phiOps:        Array!{u32}
    patches:       Array!{Patch}
    callPatches:   Array!{CallPatch}
    mergeStack:    Array!{u32}
    specWords:     Array!{u32}     // The instruction of the `OpSpecConstantOp` being declared.
    curLabel:      u32
    curFunction:   u32
    curOrd:        u32     // Position of the instruction being emitted in its function.
    variableSlots: Array!{SlotRange}     // Words of the variables of the invocation.
    sharedSlots:   Array!{SlotRange}     // Values that a lane reads in the memory of another.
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

// The text of the last rejection. An error carries a view of its message, so a message that is
// built at run time lives here until the next rejection replaces it.
var g_rejection: String

// Keeps `message` alive past the function that built it and returns the error that rejects a module.
func rejection(message: String)->SpirvError
{
    g_rejection = message
    return SpirvError{g_rejection.toString()}
}

// Builds the error that rejects a module.
func reject(message: string)->SpirvError
{
    return SpirvError{message}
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
        where ends any Module.code
    {
        .mod.code.add(value)
    }

    // Returns the site of the instruction being emitted.
    mtd site()->u32
        where ends any Module.sites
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
        where ends any Module.code
        where ends any Module.sites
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
        where ends any Module.code
        where ends any Module.sites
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
            fillUnset(.mod.unset.storage() + first, count, NoValue)
        }
    }

    // Copies words of the initial memory.
    mtd copyTemplate(dst, src, count: u32)
        where ends any Module.unset
    {
        Memory.copy(.mod.template.storage() + dst, .mod.template.storage() + src, count * 4)
        if .mod.checked
        {
            .mod.unset.resize(.mod.template.count)
            Memory.copy(.mod.unset.storage() + dst, .mod.unset.storage() + src, count * 4)
        }
    }

    // Checks an index against the number of elements of what it indexes, in a checked module.
    mtd emitIndexCheck(indexId, count: u32)
        where ends any Module.code
        where ends any Module.sites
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

    // Returns a decoration of `id`, or of a member of the struct `id`, or null.
    mtd findDeco(id: u32, kind: SpvDeco, member: u32 = WholeId)->maybe *const Deco
    {
        var index = .decoHead[id]
        while index != NoValue
        {
            let deco = ref .decos[index]
            if deco.member == member and deco.kind == kind
            {
                return deco
            }

            index = deco.next
        }

        return null
    }

    // Returns whether `id`, or a member of the struct `id`, has the decoration `kind`.
    mtd hasDeco(id: u32, kind: SpvDeco, member: u32 = WholeId)->bool => .findDeco(id, kind, member) != null

    // Returns the first operand of a decoration of `id`, or of a member of the struct `id`, `fallback` without it.
    mtd decoValue(id: u32, kind: SpvDeco, fallback: u32 = 0, member: u32 = WholeId)->u32
    {
        let deco = .findDeco(id, kind, member)
        return deco ? deco.value : fallback
    }

    // Reads a nul-terminated string of an instruction and returns its length in words.
    mtd readString(at, end: u32, text: *String)->u32
    {
        var index = at
        var done  = false
        while index < end and not done
        {
            let value = .words[index]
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

    // Rejects an opcode that the interpreter does not run.
    mtd unsupportedOp(opcode: SpvOp) fail
    {
        fail rejection(Format.toString("unsupported SPIR-V opcode %", spvOpName(cast(u32, opcode))))
    }

    // Decodes the whole module.
    mtd run() fail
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

        // Reserved first word of the move table: index zero means no moves.
        .mod.moves.add(0)
        .mod.moves.add(0)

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
        .resolveResets()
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
    {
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
                    discard .readString(at + 2, at + len, ref file)
                    .ids[.word(at, 1)].index = cast(u32, .mod.files.count)
                    .mod.files.add(#move file)
                }

            case SpvOp.Source:

                // The text follows the language, its version and its file.
                if .mod.checked and len > 4 and .mod.source.isEmpty()
                {
                    .mod.sourceFile = .ids[.word(at, 3)].index
                    discard .readString(at + 4, at + len, ref .mod.source)
                }

            case SpvOp.SourceContinued:
                if .mod.checked
                {
                    discard .readString(at + 1, at + len, ref .mod.source)
                }

            case SpvOp.ExtInstImport:
                var set: String
                discard .readString(at + 2, at + len, ref set)
                if set == "GLSL.std.450"
                {
                    .glslSet = .word(at, 1)
                }

            default:
                break
            }

            at += len
        }
    }
}
