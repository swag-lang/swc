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
    ExtSet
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

// An instruction of a function body that may write memory that a variable designates.
struct Hazard
{
    ord:    u32
    target: u32     // Variable touched, or `NoValue` when unknown.
    write:  bool
    read:   bool
    call:   bool     // A function call, which touches what it can reach.
    direct: bool     // The write of a value that computes into the variable, after it reads its operands.
}

// A store that a value can perform by itself: the instruction that computes the value writes
// the variable directly.
struct StoreSite
{
    value:    u32
    ord:      u32
    variable: u32
}

// The positions of a value that computes into a variable, from its definition to its store.
struct Span
{
    first:    u32
    last:     u32
    variable: u32
}

// A decoration of an id or of a member of a struct.
struct Deco
{
    target: u32
    member: u32
    kind:   u32
    a:      u32
    b:      u32
    next:   u32
}

// An OpPhi, waiting for the branches that feed it.
struct PhiInfo
{
    block: u32     // Label id of the block that holds the phi.
    slot:  u32
    words: u32
    first: u32     // First pair in the phi operand table.
    count: u32
}

// A word of the code that gets the position of a label once the function is complete.
struct Patch
{
    at:    u32
    label: u32
}

// A call whose entry position is not known yet.
struct CallPatch
{
    at:       u32
    function: u32
}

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

// Offset of each word of an image instruction, see imageops.swg.
const ImgLen         = 22
const ImgSpvOp       = 1
const ImgDst         = 2
const ImgDstWords    = 3
const ImgImage       = 4
const ImgCoord       = 5
const ImgCoordWords  = 6
const ImgDref        = 7
const ImgComponent   = 8
const ImgMask        = 9
const ImgBias        = 10
const ImgLod         = 11
const ImgGradX       = 12
const ImgGradY       = 13
const ImgOffset      = 14
const ImgOffsetWords = 15
const ImgSample      = 16
const ImgImageType   = 17
const ImgSync        = 18
const ImgTexel       = 19
const ImgConstOffset = 20
const ImgMinLod      = 21

// Decodes a SPIR-V module into the form that the interpreter runs.
//
// The decoder lives only while a [[Prism.SoftGpu.Spirv.Module]] is being parsed.
struct Decoder
{
    words:         [..] const u32
    mod:           *Module
    ids:           Array!{IdInfo}
    decos:         Array!{Deco}
    decoHead:      Array!{u32}
    names:         Array!{String}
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
    usesDepth:     bool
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

// Memory spaces that a pointer value can name. A pointer is two words: the space in the low four
// bits of the first word with the slot or variable index above them, then an offset.
const SpaceLocal  = 0_u32     // Words of the invocation memory (private, function, input, output).
const SpaceShared = 1_u32     // Words of the workgroup memory.
const SpaceBuffer = 2_u32     // Bytes of a resolved buffer, `index` selects the buffer slot.
const SpacePush   = 3_u32     // Bytes of the push constants.
const SpaceDesc   = 4_u32     // A descriptor: `index` selects the resource variable, the offset the array element.
const SpaceImage  = 5_u32     // Bytes of a mip level of a storage image, see texelpointer.swg.

// Returns whether a storage class uses the explicit byte layout.
// Returns whether a storage class is memory of the invocation alone.
func isLocalStorage(storage: u32)->bool
{
    return storage == cast(u32, SpvStorage.Function) or
           storage == cast(u32, SpvStorage.Private) or
           storage == cast(u32, SpvStorage.Output)
}

func isExplicit(storage: u32)->bool
{
    return storage == cast(u32, SpvStorage.Uniform) or
           storage == cast(u32, SpvStorage.StorageBuffer) or
           storage == PhysicalStorage or
           storage == cast(u32, SpvStorage.PushConstant)
}

impl Decoder
{
    // Returns the word at `index` of the instruction starting at `at`.
    #[Swag.Inline]
    mtd const word(at, index: u32)->u32 => .words[at + index]

    // Returns the type record of a type index.
    #[Swag.Inline]
    mtd const typeOf(index: u32)->*const TypeInfo => ref .mod.types[index]

    // Returns the number of words of the value of a type id.
    mtd const wordsOfType(typeId: u32)->u32 => .mod.types[.ids[typeId].type].words

    // Returns the number of words of a value id.
    mtd const wordsOfValue(valueId: u32)->u32 => .mod.types[.ids[valueId].type].words

    // Returns the first slot of a value id.
    #[Swag.Inline]
    mtd const slotOf(valueId: u32)->u32 => .ids[valueId].slot

    // Reserves words in the invocation memory and returns the first one.
    mtd alloc(count: u32)->u32
    {
        let slot = cast(u32, .mod.template.count)
        .mod.template.resize(.mod.template.count + count)
        return slot
    }

    // Appends one word of code.
    #[Swag.Inline]
    mtd emit(value: u32)
    {
        .mod.code.add(value)
    }

    // Returns the site of the instruction being emitted.
    mtd site()->u32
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
    {
        if .mod.checked
        {
            .emit(cast(u32, Ins.Check))
            .emit(.site())
        }

        .mod.code.add(cast(u32, value))
        if value == Ins.StoreW or
           value == Ins.StoreB or
           value == Ins.StoreX or
           value == Ins.CopyMem or
           value == Ins.Atomic64 or
           (value >= Ins.AtomicAdd and value <= Ins.AtomicDec)
        {
            .mod.sideEffects = true
        }
    }

    // Marks words of the initial memory as holding no value, in a checked module.
    mtd markUnset(first, count: u32)
    {
        if .mod.checked
        {
            .mod.unset.resize(.mod.template.count)
            fillUnset(.mod.unset.storage() + first, count, NoValue)
        }
    }

    // Copies words of the initial memory.
    mtd copyTemplate(dst, src, count: u32)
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

    // Returns the decoration `kind` of `id`, or `fallback`.
    mtd decoValue(id: u32, kind: SpvDeco, fallback: u32 = 0)->u32
    {
        var index = .decoHead[id]
        while index != NoValue
        {
            let deco = ref .decos[index]
            if deco.member == WholeId and deco.kind == cast(u32, kind)
            {
                return deco.a
            }

            index = deco.next
        }

        return fallback
    }

    // Returns whether `id` has the decoration `kind`.
    mtd hasDeco(id: u32, kind: SpvDeco)->bool
    {
        var index = .decoHead[id]
        while index != NoValue
        {
            let deco = ref .decos[index]
            if deco.member == WholeId and deco.kind == cast(u32, kind)
            {
                return true
            }

            index = deco.next
        }

        return false
    }

    // Returns the decoration `kind` of a member of a struct, or `fallback`.
    mtd memberDecoValue(id, member: u32, kind: SpvDeco, fallback: u32 = 0)->u32
    {
        var index = .decoHead[id]
        while index != NoValue
        {
            let deco = ref .decos[index]
            if deco.member == member and deco.kind == cast(u32, kind)
            {
                return deco.a
            }

            index = deco.next
        }

        return fallback
    }

    // Returns whether a member of a struct has a decoration.
    mtd memberHasDeco(id, member: u32, kind: SpvDeco)->bool
    {
        var index = .decoHead[id]
        while index != NoValue
        {
            let deco = ref .decos[index]
            if deco.member == member and deco.kind == cast(u32, kind)
            {
                return true
            }

            index = deco.next
        }

        return false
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

    // Builds the error of a module that uses an opcode the interpreter does not run.
    mtd unsupportedOp(opcode: u32) fail
    {
        var message = String.from("unsupported SPIR-V opcode ")
        message += spvOpName(opcode)
        fail rejection(message)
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
        .names.resize(bound)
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
            for 4
            {
                .emit(cast(u32, Ins.Nop))
            }
        }
    }

    // Collects decorations and names, which may follow the declarations that they describe.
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
                var deco: Deco
                deco.target = .word(at, 1)
                deco.member = WholeId
                deco.kind   = .word(at, 2)
                deco.a      = len > 3 ? .word(at, 3) : 0
                deco.b      = len > 4 ? .word(at, 4) : 0
                deco.next   = .decoHead[deco.target]
                .decoHead[deco.target] = cast(u32, .decos.count)
                .decos.add(deco)

            case SpvOp.MemberDecorate:
                var deco: Deco
                deco.target = .word(at, 1)
                deco.member = .word(at, 2)
                deco.kind   = .word(at, 3)
                deco.a      = len > 4 ? .word(at, 4) : 0
                deco.b      = len > 5 ? .word(at, 5) : 0
                deco.next   = .decoHead[deco.target]
                .decoHead[deco.target] = cast(u32, .decos.count)
                .decos.add(deco)

            case SpvOp.Name:
                discard .readString(at + 2, at + len, ref .names[.word(at, 1)])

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

impl Decoder
{
    // Registers a type and returns its index.
    mtd addType(id: u32, info: TypeInfo)->u32
    {
        let index = cast(u32, .mod.types.count)
        .mod.types.add(info)
        .ids[id].kind = .Type
        .ids[id].type = index
        return index
    }

    // Returns whether a value of `type` has the same explicit layout as the register layout when it
    // is reached with the given matrix stride and orientation.
    mtd isContiguous(type: u32, matrixStride: u32, rowMajor: bool)->bool
    {
        let info = .typeOf(type)
        switch info.kind
        {
        case .Bool, .Int, .Float:
            return info.elemBytes >= 4

        case .Vector:

            // The components of a column of a row-major matrix are one stride apart.
            return info.elemBytes >= 4 and not rowMajor

        case .Matrix:
            let column = .typeOf(info.elem)
            return not rowMajor and column.elemBytes >= 4 and matrixStride == column.words * 4

        case .Array:
            let elem = .typeOf(info.elem)
            return info.arrayStride == elem.words * 4 and .isContiguous(info.elem, matrixStride, rowMajor)

        case .Struct:
            for i in info.count
            {
                let member = ref .mod.members[info.first + i]
                if member.offset != member.wordOffset * 4 or not .isContiguous(member.type, member.matrixStride, member.rowMajor)
                {
                    return false
                }
            }

            return true

        default:
            return false
        }
    }

    // Decodes one type declaration.
    mtd declareType(at, len: u32, opcode: SpvOp) fail
    {
        let id = .word(at, 1)
        var info: TypeInfo
        switch opcode
        {
        case SpvOp.TypeVoid:
            info.kind = .Void

        case SpvOp.TypeBool:
            info.kind  = .Bool
            info.words = 1
            info.bits  = 32

        case SpvOp.TypeInt:
            if .word(at, 2) != 8 and .word(at, 2) != 16 and .word(at, 2) != 32 and .word(at, 2) != 64
            {
                fail reject("unsupported SPIR-V integer width (only 8, 16, 32 and 64-bit integers are executed)")
            }

            info.kind      = .Int
            info.bits      = .word(at, 2)
            info.signed    = .word(at, 3) != 0
            info.words     = Math.max(info.bits / 32, 1)
            info.elemBytes = info.bits / 8
            .typed         = .typed or info.bits != 32

        case SpvOp.TypeFloat:
            if len > 3 or (.word(at, 2) != 16 and .word(at, 2) != 32 and .word(at, 2) != 64)
            {
                fail reject("unsupported SPIR-V float (only IEEE 754 floats of 16, 32 and 64 bits are executed)")
            }

            info.kind      = .Float
            info.bits      = .word(at, 2)
            info.words     = Math.max(info.bits / 32, 1)
            info.elemBytes = info.bits / 8
            .typed         = .typed or info.bits != 32

        case SpvOp.TypeVector:
            let elem = .ids[.word(at, 2)].type
            info.kind      = .Vector
            info.elem      = elem
            info.count     = .word(at, 3)
            info.words     = info.count * .typeOf(elem).words
            info.elemBytes = .typeOf(elem).elemBytes

        case SpvOp.TypeMatrix:
            let elem = .ids[.word(at, 2)].type
            info.kind      = .Matrix
            info.elem      = elem
            info.count     = .word(at, 3)
            info.words     = info.count * .typeOf(elem).words
            info.elemBytes = .typeOf(elem).elemBytes

        case SpvOp.TypeImage:
            info.kind         = .Image
            info.words        = 2
            info.sampledType  = .ids[.word(at, 2)].type
            info.imageDim     = .word(at, 3)
            info.imageDepth   = .word(at, 4)
            info.imageArrayed = .word(at, 5)
            info.imageMs      = .word(at, 6)
            info.imageSampled = .word(at, 7)
            info.imageFormat  = .word(at, 8)
            if .isWide(info.sampledType)
            {
                fail reject("unsupported image of 64-bit integers")
            }

            if info.sampledType != NoValue and
               .typeOf(info.sampledType).kind != .Void and
               .typeOf(info.sampledType).elemBytes != 4
            {
                fail reject("unsupported image whose texels are not 32-bit wide")
            }

        case SpvOp.TypeSampler:
            info.kind  = .Sampler
            info.words = 2

        case SpvOp.TypeSampledImage:
            info.kind  = .SampledImage
            info.words = 4
            info.elem  = .ids[.word(at, 2)].type

        case SpvOp.TypeAccelerationStructureKHR:
            info.kind  = .AccelerationStructure
            info.words = StructureWords

        case SpvOp.TypeRayQueryKHR:
            info.kind  = .RayQuery
            info.words = 1

        case SpvOp.TypeArray:
            let elem   = .ids[.word(at, 2)].type
            let length = .ids[.word(at, 3)]
            if not length.constant
            {
                fail reject("unsupported array length that is not a constant")
            }

            info.kind        = .Array
            info.elem        = elem
            info.count       = length.cv
            info.words       = info.count * .typeOf(elem).words
            info.arrayStride = .decoValue(id, .ArrayStride)

        case SpvOp.TypeRuntimeArray:
            info.kind        = .RuntimeArray
            info.elem        = .ids[.word(at, 2)].type
            info.arrayStride = .decoValue(id, .ArrayStride)

        case SpvOp.TypeStruct:
            info.kind  = .Struct
            info.count = len - 2
            info.first = cast(u32, .mod.members.count)
            var offset = 0_u32
            for i in info.count
            {
                var member: MemberInfo
                member.type          = .ids[.word(at, 2 + i)].type
                member.offset        = .memberDecoValue(id, i, .Offset)
                member.wordOffset    = offset
                member.matrixStride  = .memberDecoValue(id, i, .MatrixStride)
                member.rowMajor      = .memberHasDeco(id, i, .RowMajor)
                member.builtIn       = .memberDecoValue(id, i, .BuiltIn, NoValue)
                member.location      = .memberDecoValue(id, i, .Location, NoValue)
                member.component     = .memberDecoValue(id, i, .Component)
                member.flat          = .memberHasDeco(id, i, .Flat)
                member.noPerspective = .memberHasDeco(id, i, .NoPerspective)
                member.perPrimitive  = .memberHasDeco(id, i, .PerPrimitiveEXT)
                offset               += .typeOf(member.type).words
                .mod.members.add(member)
            }

            info.words = offset
            info.block = .hasDeco(id, .Block) or .hasDeco(id, .BufferBlock)

        case SpvOp.TypePointer:
            info.kind        = .Pointer
            info.storage     = .word(at, 2)
            info.elem        = .ids[.word(at, 3)].type
            info.words       = 2
            info.arrayStride = .decoValue(id, .ArrayStride)

        case SpvOp.TypeFunction:
            info.kind = .Function

        default:
            try .unsupportedOp(cast(u32, opcode))
        }

        if .completePointer(id, info)
        {
            return
        }

        let index = .addType(id, info)
        if info.kind == .Struct
        {
            .mod.types[index].contiguous = .isContiguous(index, 0, false)
        }
        else if info.kind == .Bool or info.kind == .Int or info.kind == .Float or info.kind == .Vector
        {
            .mod.types[index].contiguous = info.elemBytes >= 4
        }
    }

    // Defines a constant of the module.
    mtd declareConstant(at, len: u32, opcode: SpvOp) fail
    {
        let typeId = .word(at, 1)
        let id     = .word(at, 2)
        let type   = .ids[typeId].type
        let words  = .typeOf(type).words
        let slot   = .alloc(words)
        .ids[id].kind    = .Value
        .ids[id].type    = type
        .ids[id].slot    = slot
        .ids[id].isConst = true
        switch opcode
        {
        case SpvOp.ConstantTrue, SpvOp.SpecConstantTrue:
            .mod.template[slot] = 1
            .ids[id].constant   = true
            .ids[id].cv         = 1

        case SpvOp.ConstantFalse, SpvOp.SpecConstantFalse:
            .ids[id].constant = true

        case SpvOp.Constant, SpvOp.SpecConstant:
            if words != 1 and words != 2
            {
                fail reject("unsupported constant width")
            }

            .mod.template[slot] = .registerWord(type, .word(at, 3))
            if words == 2
            {
                .mod.template[slot + 1] = .word(at, 4)
            }

            .ids[id].constant = true
            .ids[id].cv       = .mod.template[slot]

        case SpvOp.ConstantComposite, SpvOp.SpecConstantComposite:
            var offset = 0_u32
            for i in len - 3
            {
                let member = .word(at, 3 + i)
                let count  = .wordsOfValue(member)
                .copyTemplate(slot + offset, .slotOf(member), count)
                offset += count
            }

        case SpvOp.Undef:
            .markUnset(slot, words)

        case SpvOp.ConstantNull:

            // The slots start at zero.
            break

        default:
            try .unsupportedOp(cast(u32, opcode))
        }
    }

    // Defines a variable and returns its pointer value.
    //
    // `inFunction` is set for a variable of a function, whose initial value the caller copies when
    // the function runs.
    mtd declareVariable(at, len: u32, inFunction: bool) fail
    {
        let typeId  = .word(at, 1)
        let id      = .word(at, 2)
        let storage = .word(at, 3)
        let ptrType = .ids[typeId].type
        let pointee = .typeOf(ptrType).elem
        let pslot   = .alloc(2)
        .ids[id].kind      = .Value
        .ids[id].type      = ptrType
        .ids[id].slot      = pslot
        .ids[id].ptrStatic = true
        .ids[id].base      = id

        var w0 = 0_u32
        var w1 = 0_u32
        switch try .variableStorage(id, storage, len)
        {
        case SpvStorage.Function, SpvStorage.Private, SpvStorage.Input, SpvStorage.Output:
            let words = .typeOf(pointee).words
            w0 = SpaceLocal
            w1 = .allocVariable(words)
            if len > 4 and not inFunction
            {
                .copyTemplate(w1, .slotOf(.word(at, 4)), words)
            }
            else if isLocalStorage(storage)
            {
                .markUnset(w1, words)
            }

        case SpvStorage.Workgroup:
            w0         = SpaceShared
            w1         = .sharedTop
            .sharedTop += .typeOf(pointee).words
            if .mod.checked
            {
                .mod.sharedUnset.resize(.sharedTop)
                fillUnset(.mod.sharedUnset.storage() + w1, .sharedTop - w1, len > 4 ? 0 : NoValue)
            }

        case SpvStorage.PushConstant:
            w0 = SpacePush

        case SpvStorage.Uniform, SpvStorage.StorageBuffer, SpvStorage.UniformConstant:
            var resource: ResourceVar
            resource.id       = id
            resource.set      = .decoValue(id, .DescriptorSet)
            resource.binding  = .decoValue(id, .Binding)
            resource.writable = not .hasDeco(id, .NonWritable)
            resource.storage  = storage
            var inner = pointee
            let outer = .typeOf(pointee)
            if outer.kind == .Array or outer.kind == .RuntimeArray
            {
                resource.arrayed = true
                inner = outer.elem
            }

            resource.type = inner
            switch .typeOf(inner).kind
            {
            case .Struct:       resource.kind = .Buffer
            case .Image:        resource.kind = .Image
            case .Sampler:      resource.kind = .Sampler
            case .SampledImage: resource.kind = .SampledImage
            case .AccelerationStructure: resource.kind = .AccelerationStructure
            default:            fail reject("unsupported resource variable type")
            }

            let index = cast(u32, .mod.resources.count)
            .mod.resources.add(resource)
            .ids[id].descVar   = index
            .ids[id].descArray = resource.arrayed
            if resource.kind == .Buffer and not resource.arrayed
            {
                w0 = SpaceBuffer | (index << 4)
            }
            else
            {
                w0 = SpaceDesc | (index << 4)
            }

        default:
            var message = String.from("unsupported storage class ")
            message += Format.toString("%", storage)
            fail rejection(message)
        }

        .ids[id].ptrW0           = w0
        .ids[id].ptrW1           = w1
        .mod.template[pslot]     = w0
        .mod.template[pslot + 1] = w1
    }

    // Decodes the declarations that precede the functions.
    mtd declareModuleScope(count: u32) fail
    {
        var at     = 5_u32
        var inFunc = false
        while at < count
        {
            let first  = .words[at]
            let len    = first >> 16
            let opcode = cast(SpvOp, first & 0xFFFF)
            if len == 0
            {
                fail reject("invalid SPIR-V instruction length")
            }

            if opcode == SpvOp.Function
            {
                inFunc = true
                .functionAt.add(at)
            }
            else if opcode == SpvOp.FunctionEnd
            {
                inFunc = false
            }
            else if not inFunc
            {
                try .declareGlobal(at, len, opcode)
            }

            at += len
        }
    }

    // Decodes one instruction of the module scope.
    mtd declareGlobal(at, len: u32, opcode: SpvOp) fail
    {
        switch opcode
        {
        case SpvOp.Capability:
            let cap = .word(at, 1)
            switch cap
            {
            case 61, 62, 63, 64, 65, 66, 67, 68, 6026:
                .mod.tangled = true

            case 3, 4, 5, 6, 4429, 4430, 4436, 5345:
                var message = String.from("unsupported SPIR-V capability ")
                message += Format.toString("%", cap)
                fail rejection(message)

            default:
                break
            }

        case SpvOp.MemoryModel:
            .physical = .word(at, 1) == PhysicalAddressing
            if .word(at, 1) != 0 and not .physical
            {
                fail reject("only the Logical and PhysicalStorageBuffer64 addressing models are supported")
            }

        case SpvOp.EntryPoint:
            var decl: EntryDecl
            let model = .word(at, 1)
            switch model
            {
            case 0:
                decl.stage = .Vertex

            case 4:
                decl.stage = .Fragment

            case 5:
                decl.stage = .Compute

            case 5364:
                decl.stage = .Task

            case 5365:
                decl.stage = .Mesh

            case 3:

                // Its capability is accepted: it is also the one of a fragment shader that reads
                // `gl_PrimitiveID` or `gl_Layer`.
                fail reject("unsupported SPIR-V execution model Geometry (geometry shaders are not executed)")

            default:
                var message = String.from("unsupported execution model ")
                message += Format.toString("%", model)
                fail rejection(message)
            }

            decl.function = .word(at, 2)
            let used = .readString(at + 3, at + len, ref decl.name)
            for i in at + 3 + used until at + len
            {
                decl.interfaceIds.add(.words[i])
            }

            decl.localSize = [1, 1, 1]
            .entries.add(#move decl)

        case SpvOp.ExecutionMode:
            let target = .word(at, 1)
            for ref entry in .entries where entry.function == target
            {
                switch .word(at, 2)
                {
                case 17:
                    entry.localSize = [.word(at, 3), .word(at, 4), .word(at, 5)]

                case 7:
                    entry.originUpperLeft = true

                case 9:
                    entry.earlyFragmentTests = true

                case 12, 14, 15:
                    entry.depthReplacing = true

                case 4460, 4463:
                    if .word(at, 3) != 32
                    {
                        fail reject("unsupported float control (16 and 64-bit floats keep subnormals and round to nearest even)")
                    }

                default:
                    .meshMode(ref entry.mesh, at)
                }
            }

        case SpvOp.ExecutionModeId:
            .declareLocalSizeId(at)

        case SpvOp.TypeVoid, SpvOp.TypeBool, SpvOp.TypeInt, SpvOp.TypeFloat, SpvOp.TypeVector,
             SpvOp.TypeMatrix, SpvOp.TypeImage, SpvOp.TypeSampler, SpvOp.TypeSampledImage,
             SpvOp.TypeArray, SpvOp.TypeRuntimeArray, SpvOp.TypeStruct, SpvOp.TypePointer,
             SpvOp.TypeFunction, SpvOp.TypeAccelerationStructureKHR, SpvOp.TypeRayQueryKHR:
            try .declareType(at, len, opcode)

        case SpvOp.TypeForwardPointer:
            try .declareForwardPointer(at)

        case SpvOp.ConstantTrue, SpvOp.ConstantFalse, SpvOp.Constant, SpvOp.ConstantComposite,
             SpvOp.ConstantNull, SpvOp.SpecConstantTrue, SpvOp.SpecConstantFalse,
             SpvOp.SpecConstant, SpvOp.SpecConstantComposite, SpvOp.Undef:
            try .declareConstant(at, len, opcode)

        case SpvOp.SpecConstantOp:
            try .declareSpecOp(at, len)

        case SpvOp.Variable:
            try .declareVariable(at, len, false)

        case SpvOp.Source, SpvOp.SourceContinued, SpvOp.SourceExtension,
             SpvOp.Name, SpvOp.MemberName, SpvOp.String, SpvOp.Line,
             SpvOp.NoLine, SpvOp.Extension, SpvOp.ExtInstImport, SpvOp.Decorate,
             SpvOp.MemberDecorate, SpvOp.Nop, SpvOp.ModuleProcessed:
            break

        default:
            try .unsupportedOp(cast(u32, opcode))
        }
    }
}

// Returns the 64-bit integer operation of an opcode, or `Wide.Add` with `ok` unset.
func wideOp(opcode: SpvOp, ok: *bool)->Wide
{
    deref ok = true
    switch opcode
    {
    case SpvOp.IAdd:
        return .Add

    case SpvOp.ISub:
        return .Sub

    case SpvOp.IMul:
        return .Mul

    case SpvOp.UDiv:
        return .UDiv

    case SpvOp.SDiv:
        return .SDiv

    case SpvOp.UMod:
        return .UMod

    case SpvOp.SRem:
        return .SRem

    case SpvOp.SMod:
        return .SMod

    case SpvOp.ShiftLeftLogical:
        return .Shl

    case SpvOp.ShiftRightLogical:
        return .ShrL

    case SpvOp.ShiftRightArithmetic:
        return .ShrA

    case SpvOp.IEqual:
        return .IEq

    case SpvOp.INotEqual:
        return .INe

    case SpvOp.UGreaterThan:
        return .UGt

    case SpvOp.SGreaterThan:
        return .SGt

    case SpvOp.UGreaterThanEqual:
        return .UGe

    case SpvOp.SGreaterThanEqual:
        return .SGe

    case SpvOp.ULessThan:
        return .ULt

    case SpvOp.SLessThan:
        return .SLt

    case SpvOp.ULessThanEqual:
        return .ULe

    case SpvOp.SLessThanEqual:
        return .SLe

    case SpvOp.SNegate:
        return .Neg

    case SpvOp.BitCount:
        return .BitCount

    default:
        deref ok = false
        return .Add
    }
}

// Returns whether an opcode in a function body defines a value, so that its result type and id
// are the first two operands.
func producesValue(opcode: u32)->bool
{
    if opcode == 1 or
       opcode == 12 or
       opcode == 57 or
       opcode == 60 or
       opcode == 61 or
       opcode == 245 or
       opcode == 400 or
       (opcode >= 401 and opcode <= 403)
    {
        return true
    }

    if opcode >= 65 and opcode <= 70
    {
        return true
    }

    if opcode >= 77 and opcode <= 84
    {
        return true
    }

    if opcode >= 86 and opcode <= 107 and opcode != 99
    {
        return true
    }

    if opcode >= 109 and opcode <= 124
    {
        return true
    }

    if opcode >= 126 and opcode <= 152
    {
        return true
    }

    if opcode >= 154 and opcode <= 191
    {
        return true
    }

    if opcode >= 194 and opcode <= 205
    {
        return true
    }

    if opcode >= 207 and opcode <= 215
    {
        return true
    }

    if opcode == 227 or (opcode >= 229 and opcode <= 242)
    {
        return true
    }

    if (opcode >= 305 and opcode <= 316) or opcode == 320
    {
        return true
    }

    if (opcode >= 333 and opcode <= 366) or opcode == 4431
    {
        return true
    }

    if opcode == 4447 or opcode == 4477 or opcode == 4479 or (opcode >= 6016 and opcode <= 6032)
    {
        return true
    }

    if opcode == 4450 or opcode == 4451 or opcode == 4452 or opcode == 5381
    {
        return true
    }

    return false
}

// Returns whether an instruction writes its result at its first operand, from words that are
// not the result, so that its destination can be changed to another variable.
func writesDestinationFirst(ins: Ins)->bool
{
    if ins >= Ins.IAdd and ins <= Ins.SignBit
    {
        return true
    }

    if ins >= Ins.AnyOf and ins <= Ins.AllOf
    {
        return true
    }

    if ins >= Ins.Select and ins <= Ins.InsertDyn
    {
        return true
    }

    return ins == Ins.LoadB or ins == Ins.LoadD or ins == Ins.LoadX or ins == Ins.ExtInst
}

// Returns the binary operation that an opcode maps to, or `Ins.Nop`.
func binaryIns(opcode: SpvOp)->Ins
{
    switch opcode
    {
    case SpvOp.IAdd:                             return .IAdd
    case SpvOp.ISub:                             return .ISub
    case SpvOp.IMul:                             return .IMul
    case SpvOp.UDiv:                             return .UDiv
    case SpvOp.SDiv:                             return .SDiv
    case SpvOp.UMod:                             return .UMod
    case SpvOp.SRem:                             return .SRem
    case SpvOp.SMod:                             return .SMod
    case SpvOp.ShiftLeftLogical:                 return .Shl
    case SpvOp.ShiftRightLogical:                return .ShrL
    case SpvOp.ShiftRightArithmetic:             return .ShrA
    case SpvOp.BitwiseOr, SpvOp.LogicalOr:       return .Or
    case SpvOp.BitwiseXor:                       return .Xor
    case SpvOp.BitwiseAnd, SpvOp.LogicalAnd:     return .And
    case SpvOp.FAdd:                             return .FAdd
    case SpvOp.FSub:                             return .FSub
    case SpvOp.FMul:                             return .FMul
    case SpvOp.FDiv:                             return .FDiv
    case SpvOp.FRem:                             return .FRem
    case SpvOp.FMod:                             return .FMod
    case SpvOp.IEqual, SpvOp.LogicalEqual:       return .IEq
    case SpvOp.INotEqual, SpvOp.LogicalNotEqual: return .INe
    case SpvOp.UGreaterThan:                     return .UGt
    case SpvOp.SGreaterThan:                     return .SGt
    case SpvOp.UGreaterThanEqual:                return .UGe
    case SpvOp.SGreaterThanEqual:                return .SGe
    case SpvOp.ULessThan:                        return .ULt
    case SpvOp.SLessThan:                        return .SLt
    case SpvOp.ULessThanEqual:                   return .ULe
    case SpvOp.SLessThanEqual:                   return .SLe
    case SpvOp.FOrdEqual:                        return .FEq
    case SpvOp.FOrdNotEqual:                     return .FNe
    case SpvOp.FOrdLessThan:                     return .FLt
    case SpvOp.FOrdGreaterThan:                  return .FGt
    case SpvOp.FOrdLessThanEqual:                return .FLe
    case SpvOp.FOrdGreaterThanEqual:             return .FGe
    case SpvOp.FUnordEqual:                      return .FUEq
    case SpvOp.FUnordNotEqual:                   return .FUNe
    case SpvOp.FUnordLessThan:                   return .FULt
    case SpvOp.FUnordGreaterThan:                return .FUGt
    case SpvOp.FUnordLessThanEqual:              return .FULe
    case SpvOp.FUnordGreaterThanEqual:           return .FUGe
    case SpvOp.Ordered:                          return .FOrdered
    case SpvOp.Unordered:                        return .FUnordered
    case SpvOp.IAddCarry:                        return .IAddCarry
    case SpvOp.ISubBorrow:                       return .ISubBorrow
    case SpvOp.UMulExtended:                     return .UMulExt
    case SpvOp.SMulExtended:                     return .SMulExt
    default:                                     return .Nop
    }
}

// Returns the unary operation that an opcode maps to, or `Ins.Nop`.
func unaryIns(opcode: SpvOp)->Ins
{
    switch opcode
    {
    case SpvOp.SNegate:     return .SNeg
    case SpvOp.FNegate:     return .FNeg
    case SpvOp.Not:         return .Not
    case SpvOp.LogicalNot:  return .LNot
    case SpvOp.ConvertFToS: return .FToS
    case SpvOp.ConvertFToU: return .FToU
    case SpvOp.ConvertSToF: return .SToF
    case SpvOp.ConvertUToF: return .UToF
    case SpvOp.IsNan:       return .IsNan
    case SpvOp.IsInf:       return .IsInf
    case SpvOp.IsFinite:    return .IsFinite
    case SpvOp.IsNormal:    return .IsNormal
    case SpvOp.BitCount:    return .BitCount
    case SpvOp.BitReverse:  return .BitRev
    case SpvOp.SignBitSet:  return .SignBit
    case SpvOp.Bitcast, SpvOp.CopyLogical: return .Copy
    case SpvOp.Any:         return .AnyOf
    case SpvOp.All:         return .AllOf
    default:                return .Nop
    }
}

impl Decoder
{
    // Defines the value of an instruction result and reserves its words.
    mtd defineValue(typeId, id: u32)
    {
        let type = .ids[typeId].type
        .ids[id].kind = .Value
        .ids[id].type = type
        .ids[id].slot = .alloc(.typeOf(type).words)
    }

    // Reserves the words of every value of a function and collects its phis.
    mtd declareFunction(at: u32) fail
    {
        var fn: FunctionInfo
        fn.id         = .word(at, 2)
        fn.returnType = .ids[.word(at, 1)].type
        let index = cast(u32, .mod.functions.count)
        .ids[fn.id].kind  = .Function
        .ids[fn.id].index = index

        var block = 0_u32
        var pos   = at + (.words[at] >> 16)
        while true
        {
            let first  = .words[pos]
            let len    = first >> 16
            let opcode = first & 0xFFFF
            if opcode == cast(u32, SpvOp.FunctionEnd)
            {
                break
            }

            if len == 0
            {
                fail reject("invalid SPIR-V instruction length")
            }

            switch cast(SpvOp, opcode)
            {
            case SpvOp.FunctionParameter:
                .defineValue(.word(pos, 1), .word(pos, 2))
                fn.params.add(.slotOf(.word(pos, 2)))
                fn.paramWords.add(.wordsOfValue(.word(pos, 2)))

            case SpvOp.Label:
                block = .word(pos, 1)
                .ids[block].kind = .Label

            case SpvOp.Variable:
                try .declareVariable(pos, len, true)

            case SpvOp.Phi:
                .defineValue(.word(pos, 1), .word(pos, 2))
                var phi: PhiInfo
                phi.block = block
                phi.slot  = .slotOf(.word(pos, 2))
                phi.words = .wordsOfValue(.word(pos, 2))
                phi.first = cast(u32, .phiOps.count)
                phi.count = (len - 3) / 2
                for i in len - 3
                {
                    .phiOps.add(.word(pos, 3 + i))
                }

                .phis.add(phi)

            default:
                if producesValue(opcode)
                {
                    .defineValue(.word(pos, 1), .word(pos, 2))
                }
            }

            pos += len
        }

        .mod.functions.add(#move fn)
    }

    // Returns the index of the moves that an edge to `target` applies, or zero when no phi needs one.
    mtd edge(target: u32)->u32
    {
        var entries: Array!{u32}
        for phi in .phis where phi.block == target
        {
            for pair in phi.count
            {
                if .phiOps[phi.first + pair * 2 + 1] != .curLabel
                {
                    continue
                }

                let source = .phiOps[phi.first + pair * 2]
                entries.add(phi.slot)
                entries.add(.slotOf(source))
                entries.add(phi.words)
            }
        }

        if entries.count == 0
        {
            return 0
        }

        let count   = entries.count / 3
        var overlap = false
        for i in count
        {
            for j in count where i != j
            {
                let dst = entries[i * 3]
                let dw  = entries[i * 3 + 2]
                let src = entries[j * 3 + 1]
                let sw  = entries[j * 3 + 2]
                if dst < src + sw and src < dst + dw
                {
                    overlap = true
                }
            }
        }

        let index = cast(u32, .mod.moves.count)
        .mod.moves.add(cast(u32, count))
        .mod.moves.add(overlap ? 1 : 0)
        if overlap
        {
            var words = 0_u32
            for i in count
            {
                words += entries[i * 3 + 2]
            }

            .mod.scratchWords = Math.max(.mod.scratchWords, words)
        }

        for value in entries
        {
            .mod.moves.add(value)
        }

        return index
    }

    // Emits a branch to a label, patching its position once the function is complete.
    mtd emitBranch(target: u32)
    {
        .op(.Br)
        .patches.add({cast(u32, .mod.code.count), target})
        .emit(0)
        .emit(.edge(target))
    }

    // Emits the operation that clamps nothing and copies words, picking the short form for one word.
    mtd emitCopy(dst, src, words: u32)
    {
        if words == 0
        {
            return
        }

        if words == 1
        {
            .op(.Copy1)
            .emit(dst)
            .emit(src)
            return
        }

        .op(.Copy)
        .emit(dst)
        .emit(src)
        .emit(words)
    }
}

impl Decoder
{
    // Emits an access chain: the constant part folds into the pointer, the dynamic part becomes
    // arithmetic on the pointer.
    mtd emitChain(at, len: u32) fail
    {
        let resId    = .word(at, 2)
        let baseId   = .word(at, 3)
        let base     = .ids[baseId]
        let ptr      = .typeOf(base.type)
        let explicit = isExplicit(ptr.storage)

        var cur        = ptr.elem
        var curSlot    = base.slot
        var isStatic   = base.ptrStatic and cast(SpvOp, .words[at] & 0xFFFF) != SpvOp.PtrAccessChain
        var w0         = base.ptrW0
        var w1         = base.ptrW1
        var constOff   = 0_u32
        var mStride    = base.mStride
        var mRow       = base.mRow
        var rowPending = base.mRow and .typeOf(cur).kind == .Vector
        var dyn: Array!{u32}
        let dst        = .slotOf(resId)

        var pos = 4_u32
        if cast(SpvOp, .words[at] & 0xFFFF) == SpvOp.PtrAccessChain
        {
            // The first index moves the pointer itself, by whole elements.
            let element = .word(at, pos)
            let stride  = try .elementStride(ptr)
            pos += 1
            if .ids[element].constant
            {
                constOff += .ids[element].cv * stride
            }
            else
            {
                dyn.add(.slotOf(element))
                dyn.add(stride)
            }
        }

        if base.descArray
        {
            let indexId  = .word(at, pos)
            let resource = .mod.resources[base.descVar]
            let array    = .typeOf(ptr.elem)
            pos += 1
            cur = resource.type
            if array.kind == .Array
            {
                .emitIndexCheck(indexId, array.count)
            }

            if resource.kind == .Buffer
            {
                .op(.DescBuf)
                .emit(dst)
                .emit(base.descVar)
                .emit(.slotOf(indexId))
                isStatic = false
                curSlot  = dst
            }
            else if .ids[indexId].constant
            {
                w1 = .ids[indexId].cv
            }
            else
            {
                .op(.DescIdx)
                .emit(dst)
                .emit(base.descVar)
                .emit(.slotOf(indexId))
                isStatic = false
                curSlot  = dst
            }
        }

        while pos < len
        {
            let indexId = .word(at, pos)
            pos += 1
            let info    = .typeOf(cur)
            var stride  = 0_u32
            var indexed = true
            switch info.kind
            {
            case .Struct:
                if not .ids[indexId].constant
                {
                    fail reject("a struct member index must be a constant")
                }

                let member = ref .mod.members[info.first + .ids[indexId].cv]
                constOff += explicit ? member.offset : member.wordOffset
                mStride  = member.matrixStride
                mRow     = member.rowMajor
                cur      = member.type
                indexed  = false

            case .Array, .RuntimeArray:
                stride = explicit ? info.arrayStride : .typeOf(info.elem).words
                cur    = info.elem

            case .Matrix:
                if not explicit
                {
                    stride = .typeOf(info.elem).words
                }
                else if mStride == 0
                {
                    fail reject("unsupported access to a matrix through a variable pointer")
                }
                else if mRow
                {
                    stride     = info.elemBytes
                    rowPending = true
                }
                else
                {
                    stride = mStride
                }

                cur = info.elem

            case .Vector:
                if not explicit
                {
                    stride = .typeOf(info.elem).words
                }
                else
                {
                    stride     = rowPending ? mStride : info.elemBytes
                    rowPending = false
                }

                cur = info.elem

            default:
                fail reject("an access chain indexes a type that cannot be indexed")
            }

            if indexed
            {
                if info.kind != .RuntimeArray
                {
                    .emitIndexCheck(indexId, info.count)
                }

                if .ids[indexId].constant
                {
                    constOff += .ids[indexId].cv * stride
                }
                else
                {
                    dyn.add(.slotOf(indexId))
                    dyn.add(stride)
                }
            }
        }

        let res = ref .ids[resId]
        res.mStride = mStride
        res.mRow    = mRow and not isComponent(.typeOf(cur).kind)
        if isStatic and dyn.count == 0
        {
            res.ptrStatic               = true
            res.ptrW0                   = w0
            res.ptrW1                   = w1 + constOff
            .mod.template[res.slot]     = w0
            .mod.template[res.slot + 1] = w1 + constOff
            return
        }

        res.ptrStatic = false
        var source = curSlot
        if constOff == 0 and dyn.count == 0
        {
            // The chain adds nothing: the result is the base pointer itself.
            res.slot = source
            return
        }

        if constOff != 0
        {
            .op(ptr.storage == PhysicalStorage ? Ins.AddrAdd : Ins.PtrAdd)
            .emit(dst)
            .emit(source)
            .emit(constOff)
            source = dst
        }

        for i in dyn.count / 2
        {
            .op(ptr.storage == PhysicalStorage ? Ins.AddrMad : Ins.PtrMad)
            .emit(dst)
            .emit(source)
            .emit(dyn[i * 2])
            .emit(dyn[i * 2 + 1])
            source = dst
        }
    }

    // Emits a load of the value that a pointer designates.
    mtd emitLoad(at: u32) fail
    {
        let resId     = .word(at, 2)
        let ptrId     = .word(at, 3)
        let ptr       = .ids[ptrId]
        let ptrType   = .typeOf(ptr.type)
        let valueType = .ids[resId].type
        let words     = .typeOf(valueType).words
        let dst       = .slotOf(resId)
        let storage   = ptrType.storage
        if storage == cast(u32, SpvStorage.UniformConstant)
        {
            .op(.LoadD)
            .emit(dst)
            .emit(ptr.slot)
            .emit(words)
        }
        else if isExplicit(storage)
        {
            if .isContiguous(valueType, ptr.mStride, ptr.mRow)
            {
                .op(.LoadB)
                .emit(dst)
                .emit(ptr.slot)
                .emit(words)
            }
            else
            {
                try .requireLayout(ref ptr, valueType)
                .op(.LoadX)
                .emit(dst)
                .emit(ptr.slot)
                .emit(valueType)
                .emit(ptr.mStride | (ptr.mRow ? 0x8000_0000 : 0))
            }
        }
        else if ptr.ptrStatic and (ptr.ptrW0 & 15) == SpaceLocal
        {
            if not .forwardLoad(resId, ptr.base, ptr.ptrW1)
            {
                .emitCopy(dst, ptr.ptrW1, words)
            }
        }
        else
        {
            .op(.LoadW)
            .emit(dst)
            .emit(ptr.slot)
            .emit(words)
        }
    }

    // Emits a store through a pointer.
    mtd emitStore(ptrId, valueId: u32) fail
    {
        let ptr       = .ids[ptrId]
        let ptrType   = .typeOf(ptr.type)
        let valueType = .ids[valueId].type
        let words     = .typeOf(valueType).words
        let src       = .slotOf(valueId)
        if isExplicit(ptrType.storage)
        {
            if .isContiguous(valueType, ptr.mStride, ptr.mRow)
            {
                .op(.StoreB)
                .emit(ptr.slot)
                .emit(src)
                .emit(words)
            }
            else
            {
                try .requireLayout(ref ptr, valueType)
                .op(.StoreX)
                .emit(ptr.slot)
                .emit(src)
                .emit(valueType)
                .emit(ptr.mStride | (ptr.mRow ? 0x8000_0000 : 0))
            }
        }
        else if ptr.ptrStatic and (ptr.ptrW0 & 15) == SpaceLocal
        {
            let value = ref .ids[valueId]
            if value.retarget and
               value.defPos != NoValue and
               value.fnStamp == .curFunction and
               .retargetDefinition(valueId, ptr.ptrW1, words)
            {
                // The instructions that computed the value write the variable themselves.
                return
            }
            else
            {
                .emitCopy(ptr.ptrW1, src, words)
            }
        }
        else
        {
            // A store to memory that only this invocation sees is not a side effect for the others.
            let effects = .mod.sideEffects
            .op(.StoreW)
            .emit(ptr.slot)
            .emit(src)
            .emit(words)
            if isLocalStorage(ptrType.storage)
            {
                .mod.sideEffects = effects
            }
        }
    }

    // Makes the instructions that define a value write `words` words at `dst` instead of its own
    // slot, and returns whether it can: nothing that they read may be overwritten before it is read.
    mtd retargetDefinition(valueId, dst, words: u32)->bool
    {
        let value = ref .ids[valueId]
        let code  = .mod.code.storage()
        if not value.defCopies
        {
            // One instruction. It may read the words that it writes when it handles them one at a
            // time, from the same position.
            let opcode      = cast(SpvOp, .words[value.defAt] & 0xFFFF)
            let len         = .words[value.defAt] >> 16
            let binary      = binaryIns(opcode)
            let unary       = unaryIns(opcode)
            var elementwise = 0_u32
            if binary >= Ins.IAdd and binary <= Ins.FUnordered
            {
                elementwise = 2
            }
            else if unary >= Ins.SNeg and unary <= Ins.SignBit
            {
                elementwise = 1
            }
            else if opcode == SpvOp.VectorTimesScalar or opcode == SpvOp.MatrixTimesScalar
            {
                elementwise = 1
            }

            for i in 3 until len
            {
                let w = .words[value.defAt + i]
                if w >= .ids.count or
                   .ids[w].kind != .Value or
                   .ids[w].slot == NoValue or
                   .typeOf(.ids[w].type).words == 0
                {
                    continue
                }

                let first = .ids[w].slot
                let count = .typeOf(.ids[w].type).words
                if first < dst + words and dst < first + count
                {
                    if i - 3 >= elementwise or first != dst or count != words
                    {
                        return false
                    }
                }
            }

            code[value.defPos + 1] = dst
            return true
        }

        // Copies: a source that overlaps the destination must be the word it is copied to.
        let slot = .ids[valueId].slot
        var at   = value.defPos
        while at < value.defEnd
        {
            let isOne = code[at] == cast(u32, Ins.Copy1)
            let n     = isOne ? 1 : code[at + 3]
            let d     = code[at + 1] - slot + dst
            let src   = code[at + 2]
            if src < dst + words and dst < src + n and src != d
            {
                return false
            }

            at += isOne ? 3 : 4
        }

        at = value.defPos
        while at < value.defEnd
        {
            code[at + 1] = code[at + 1] - slot + dst
            at += code[at] == cast(u32, Ins.Copy1) ? 3 : 4
        }

        return true
    }

    // Walks literal indices of a composite and returns the word offset and the type reached.
    mtd compositeOffset(type: u32, at, first, last: u32, offset: *u32)->u32
    {
        var cur = type
        deref offset = 0
        for i in first until last
        {
            let index = .word(at, i)
            let info  = .typeOf(cur)
            switch info.kind
            {
            case .Struct:
                let member = ref .mod.members[info.first + index]
                deref offset += member.wordOffset
                cur = member.type

            case .Vector, .Matrix, .Array:
                deref offset += index * .typeOf(info.elem).words
                cur = info.elem

            default:
                break
            }
        }

        return cur
    }

    // Emits the operations of one image instruction.
    mtd emitImage(at, len: u32, opcode: SpvOp) fail
    {
        var rec: [ImgLen] u32
        for i in ImgLen
        {
            rec[i] = NoValue
        }

        rec[ImgSpvOp] = cast(u32, opcode)
        var hasResult = true
        var operand   = 0_u32
        var imageId   = .word(at, 3)
        switch opcode
        {
        case SpvOp.ImageSampleImplicitLod, SpvOp.ImageSampleExplicitLod:
            rec[ImgCoord]      = .slotOf(.word(at, 4))
            rec[ImgCoordWords] = .wordsOfValue(.word(at, 4))
            operand            = 5

        case SpvOp.ImageSampleProjImplicitLod, SpvOp.ImageSampleProjExplicitLod:
            rec[ImgCoord]      = .slotOf(.word(at, 4))
            rec[ImgCoordWords] = .wordsOfValue(.word(at, 4))
            operand            = 5

        case SpvOp.ImageSampleDrefImplicitLod, SpvOp.ImageSampleDrefExplicitLod,
             SpvOp.ImageSampleProjDrefImplicitLod,
             SpvOp.ImageSampleProjDrefExplicitLod, SpvOp.ImageDrefGather:
            rec[ImgCoord]      = .slotOf(.word(at, 4))
            rec[ImgCoordWords] = .wordsOfValue(.word(at, 4))
            rec[ImgDref]       = .slotOf(.word(at, 5))
            operand            = 6

        case SpvOp.ImageGather:
            rec[ImgCoord]      = .slotOf(.word(at, 4))
            rec[ImgCoordWords] = .wordsOfValue(.word(at, 4))
            rec[ImgComponent]  = .slotOf(.word(at, 5))
            operand            = 6

        case SpvOp.ImageFetch, SpvOp.ImageRead:
            rec[ImgCoord]      = .slotOf(.word(at, 4))
            rec[ImgCoordWords] = .wordsOfValue(.word(at, 4))
            operand            = 5

        case SpvOp.ImageWrite:
            hasResult          = false
            imageId            = .word(at, 1)
            rec[ImgCoord]      = .slotOf(.word(at, 2))
            rec[ImgCoordWords] = .wordsOfValue(.word(at, 2))
            rec[ImgTexel]      = .slotOf(.word(at, 3))
            rec[ImgDstWords]   = .wordsOfValue(.word(at, 3))
            operand            = 4

        case SpvOp.ImageQuerySizeLod:
            rec[ImgLod] = .slotOf(.word(at, 4))

        case SpvOp.ImageQuerySize, SpvOp.ImageQueryLevels, SpvOp.ImageQuerySamples:
            break

        case SpvOp.ImageQueryLod:
            rec[ImgCoord]      = .slotOf(.word(at, 4))
            rec[ImgCoordWords] = .wordsOfValue(.word(at, 4))

        default:
            try .unsupportedOp(cast(u32, opcode))
        }

        if hasResult
        {
            rec[ImgDst]      = .slotOf(.word(at, 2))
            rec[ImgDstWords] = .wordsOfValue(.word(at, 2))
        }

        rec[ImgImage]     = .slotOf(imageId)
        rec[ImgImageType] = .ids[imageId].type
        rec[ImgMask]      = 0
        if operand != 0 and operand < len
        {
            let mask = .word(at, operand)
            rec[ImgMask] = mask
            if (mask & 0x20) != 0 and opcode != SpvOp.ImageGather and opcode != SpvOp.ImageDrefGather
            {
                fail reject("the image operand ConstOffsets belongs to a gather")
            }

            var next = operand + 1
            if (mask & 0x1) != 0
            {
                rec[ImgBias] = .slotOf(.word(at, next))
                next         += 1
            }

            if (mask & 0x2) != 0
            {
                rec[ImgLod] = .slotOf(.word(at, next))
                next        += 1
            }

            if (mask & 0x4) != 0
            {
                rec[ImgGradX] = .slotOf(.word(at, next))
                rec[ImgGradY] = .slotOf(.word(at, next + 1))
                next += 2
            }

            if (mask & 0x8) != 0
            {
                rec[ImgConstOffset] = .slotOf(.word(at, next))
                rec[ImgOffsetWords] = .wordsOfValue(.word(at, next))
                next += 1
            }

            if (mask & 0x10) != 0
            {
                rec[ImgOffset]      = .slotOf(.word(at, next))
                rec[ImgOffsetWords] = .wordsOfValue(.word(at, next))
                next += 1
            }

            if (mask & 0x20) != 0
            {
                rec[ImgConstOffset] = .slotOf(.word(at, next))
                rec[ImgOffsetWords] = .wordsOfValue(.word(at, next))
                next += 1
            }

            if (mask & 0x40) != 0
            {
                rec[ImgSample] = .slotOf(.word(at, next))
                next += 1
            }

            if (mask & 0x80) != 0
            {
                rec[ImgMinLod] = .slotOf(.word(at, next))
                next += 1
            }
        }

        let implicit = opcode == SpvOp.ImageSampleImplicitLod or
                       opcode == SpvOp.ImageSampleDrefImplicitLod or
                       opcode == SpvOp.ImageSampleProjImplicitLod or
                       opcode == SpvOp.ImageSampleProjDrefImplicitLod or
                       opcode == SpvOp.ImageQueryLod
        rec[ImgSync] = implicit ? 1 : 0
        if implicit
        {
            .shareValue(rec[ImgCoord], rec[ImgCoordWords])
        }

        .op(.Img)
        for i in 1 until ImgLen
        {
            .emit(rec[i])
        }
    }
}

impl Decoder
{
    // Emits the code of one function.
    mtd emitFunction(at, index: u32) fail
    {
        .curFunction = index
        .analyzeFunction(at, index)
        .curOrd = 0
        .mod.functions[index].entryPc = cast(u32, .mod.code.count)
        .mergeStack.clear()
        .patches.clear()
        .beginLoops(at)

        var pos = at + (.words[at] >> 16)
        while true
        {
            let first  = .words[pos]
            let len    = first >> 16
            let opcode = cast(SpvOp, first & 0xFFFF)
            if opcode == SpvOp.FunctionEnd
            {
                break
            }

            .curAt   = pos
            .curSite = NoValue
            let start = cast(u32, .mod.code.count)
            if .physical
            {
                try .emitAddressed(pos, len, opcode)
            }
            else
            {
                try .emitInstruction(pos, len, opcode)
            }

            if producesValue(cast(u32, opcode)) and .mod.code.count > start
            {
                let first   = cast(Ins, .mod.code[start])
                let defined = ref .ids[.word(pos, 2)]
                if writesDestinationFirst(first)
                {
                    defined.defPos    = start
                    defined.defAt     = pos
                    defined.defCopies = false
                }
                else if first == Ins.Copy1 or first == Ins.Copy
                {
                    defined.defPos    = start
                    defined.defEnd    = cast(u32, .mod.code.count)
                    defined.defAt     = pos
                    defined.defCopies = true
                }
            }

            if opcode != SpvOp.Label
            {
                .curOrd += 1
            }

            pos += len
        }

        for patch in .patches
        {
            .mod.code[patch.at] = .ids[patch.label].index
        }

        try .endLoops()
    }

    // Records how the values of a function are used, so that a value that only copies words of
    // memory can read them in place instead of copying them.
    //
    // A position counts the instructions of the function. A value is forwardable when every
    // mention of it is in its own block, and the words that it reads are not written between its
    // definition and its last mention.
    mtd analyzeFunction(at, index: u32)
    {
        .hazards.clear()
        .stores.clear()

        // Define the values first: a phi may mention a value that comes later.
        var pos   = at + (.words[at] >> 16)
        var block = 0_u32
        var ord   = 0_u32
        while true
        {
            let first  = .words[pos]
            let len    = first >> 16
            let opcode = first & 0xFFFF
            if opcode == cast(u32, SpvOp.FunctionEnd)
            {
                break
            }

            if opcode == cast(u32, SpvOp.Label)
            {
                block += 1
            }
            else
            {
                if producesValue(opcode)
                {
                    let id = ref .ids[.word(pos, 2)]
                    id.fnStamp  = index
                    id.defBlock = block
                    id.lastUse  = ord
                    id.uses     = 0
                    id.retarget = false
                    id.defPos   = NoValue
                    id.phi      = opcode == cast(u32, SpvOp.Phi) or opcode == cast(u32, SpvOp.FunctionParameter)
                    id.escapes  = id.phi
                    id.aliasVar = NoValue
                    id.validOrd = ord
                    id.base     = NoValue
                }

                ord += 1
            }

            pos += len
        }

        // Find the mentions, the pointers that reach each variable and the writes.
        pos   = at + (.words[at] >> 16)
        block = 0
        ord   = 0
        while true
        {
            let first  = .words[pos]
            let len    = first >> 16
            let opcode = first & 0xFFFF
            if opcode == cast(u32, SpvOp.FunctionEnd)
            {
                break
            }

            if opcode == cast(u32, SpvOp.Label)
            {
                block += 1
                pos   += len
                continue
            }

            let firstOperand = producesValue(opcode) ? 3 : 1
            for i in firstOperand until len
            {
                let w = .words[pos + i]
                if w < .ids.count and .ids[w].fnStamp == index
                {
                    let id = ref .ids[w]
                    if id.defBlock != block or opcode == cast(u32, SpvOp.Phi)
                    {
                        id.escapes = true
                    }
                    else
                    {
                        id.uses += 1
                        if ord > id.lastUse
                        {
                            id.lastUse = ord
                        }
                    }
                }
            }

            switch cast(SpvOp, opcode)
            {
            case SpvOp.AccessChain, SpvOp.InBoundsAccessChain,
                 SpvOp.PtrAccessChain, SpvOp.CopyObject:
                .ids[.word(pos, 2)].base = .ids[.word(pos, 3)].base

            case SpvOp.Load:
                .hazards.add({ord, .ids[.word(pos, 3)].base, false, true, false, false})

            case SpvOp.Store:
                .hazards.add({ord, .ids[.word(pos, 1)].base, true, false, false, false})
                .stores.add({.word(pos, 2), ord, .ids[.word(pos, 1)].base})

            case SpvOp.CopyMemory:
                .hazards.add({ord, .ids[.word(pos, 1)].base, true, false, false, false})
                .hazards.add({ord, .ids[.word(pos, 2)].base, false, true, false, false})

            case SpvOp.FunctionCall:
                .hazards.add({ord, NoValue, true, true, true, false})
                for i in 4 until len
                {
                    let base = .ids[.word(pos, i)].base
                    if base != NoValue
                    {
                        .ids[base].varEscaped = true
                    }
                }

            case SpvOp.DemoteToHelperInvocation:
                let variable = .helperVariable()
                if variable != NoValue
                {
                    .hazards.add({ord, variable, true, false, false, false})
                }

            case SpvOp.ExtInst:
                let glslOp = .word(pos, 4)
                if glslOp == cast(u32, GlslOp.Modf) or glslOp == cast(u32, GlslOp.Frexp)
                {
                    .hazards.add({ord, NoValue, true, true, false, false})
                }

            default:
                if opcode >= cast(u32, SpvOp.AtomicLoad) and opcode <= cast(u32, SpvOp.AtomicXor)
                {
                    .hazards.add({ord, NoValue, true, true, false, false})
                }
            }

            ord += 1
            pos += len
        }

        // A value that is only stored to a variable can compute into it, when nothing touches the
        // variable between the two.
        .spans.clear()
        for site in .stores
        {
            let id = ref .ids[site.value]
            if id.fnStamp != index or id.escapes or id.uses != 1
            {
                continue
            }

            let variable = site.variable
            if variable == NoValue
            {
                continue
            }

            var free = true
            for h in .hazards
            {
                if h.ord <= id.validOrd or h.ord >= site.ord
                {
                    continue
                }

                if not (h.read or h.write)
                {
                    continue
                }

                if h.call ? not .isPrivateTo(variable) : (h.target == NoValue or h.target == variable)
                {
                    free = false
                    break
                }
            }

            if free
            {
                for span in .spans
                {
                    if span.variable == variable and id.validOrd < span.last and span.first < site.ord
                    {
                        free = false
                    }
                }
            }

            if free
            {
                id.retarget = true
                .spans.add({id.validOrd, site.ord, variable})
                .hazards.add({id.validOrd, variable, true, false, false, true})
            }
        }
    }

    // Returns whether a value can read the words of memory in place of holding a copy of them.
    //
    // `variable` is the variable whose words are read, or `NoValue` for words that never change.
    // They must keep their value until the last mention of the value, from position `from`.
    // A checked module copies every value, so that a check finds it at its own place.
    mtd canForward(value, variable, from: u32)->bool
    {
        if .mod.checked
        {
            return false
        }

        let id = ref .ids[value]
        if id.fnStamp != .curFunction or id.escapes
        {
            return false
        }

        if variable == NoValue
        {
            return true
        }

        let local = .isPrivateTo(variable)
        for h in .hazards
        {
            if h.ord <= from or h.ord > id.lastUse or not h.write
            {
                continue
            }

            if h.direct and h.ord == id.lastUse and h.target == variable
            {
                // The instruction reads the words before it writes them: checked when it is retargeted.
                continue
            }

            if h.call
            {
                if not local
                {
                    return false
                }
            }
            else if h.target == NoValue or h.target == variable
            {
                return false
            }
        }

        return true
    }

    // Returns whether only the instructions of the function itself can reach a variable.
    mtd isPrivateTo(variable: u32)->bool
    {
        return .typeOf(.ids[variable].type).storage == cast(u32, SpvStorage.Function) and not .ids[variable].varEscaped
    }

    // Makes `value` read the words of a variable at `slot` instead of copying them, and returns whether it can.
    mtd forwardLoad(value, variable, slot: u32)->bool
    {
        if variable == NoValue or not .canForward(value, variable, .ids[value].validOrd)
        {
            return false
        }

        .applyForward(value, variable, .ids[value].validOrd, slot)
        return true
    }

    // Makes `value` read `offset` words into the words of `source` instead of copying them, and returns whether it can.
    mtd forwardValue(value, source, offset: u32)->bool
    {
        let src      = ref .ids[source]
        var variable = NoValue
        var from     = .ids[value].validOrd
        if src.fnStamp == .curFunction
        {
            if src.phi
            {
                return false
            }

            if src.aliasVar != NoValue
            {
                if src.defBlock != .ids[value].defBlock
                {
                    return false
                }

                variable = src.aliasVar
                from     = src.validOrd
            }
        }

        if not .canForward(value, variable, from)
        {
            return false
        }

        .applyForward(value, variable, from, src.slot + offset)
        return true
    }

    mtd applyForward(value, variable, from, slot: u32)
    {
        let id = ref .ids[value]
        id.slot     = slot
        id.aliasVar = variable
        id.validOrd = from
    }

    // Returns whether a type is a 64-bit integer or a vector of them.
    mtd isWide(type: u32)->bool
    {
        var scalar = type
        if .typeOf(scalar).kind == .Vector
        {
            scalar = .typeOf(scalar).elem
        }

        return .typeOf(scalar).kind == .Int and .typeOf(scalar).bits == 64
    }

    // Returns the number of elements of a scalar or vector type.
    mtd elementCount(type: u32)->u32
    {
        return .typeOf(type).kind == .Vector ? .typeOf(type).count : 1
    }

    // Emits a 64-bit integer instruction `[op, sub, d, a, b, lanes, bStride]`.
    mtd emitWide(sub: Wide, d, a, b, lanes, bStride: u32)
    {
        .op(.Int64)
        .emit(cast(u32, sub))
        .emit(d)
        .emit(a)
        .emit(b)
        .emit(lanes)
        .emit(bStride)
    }

    // Emits the instructions that work on 64-bit integers, and returns whether `opcode` is one.
    mtd emitWideInstruction(at, len: u32, opcode: SpvOp)->bool fail
    {
        var ok = false
        switch opcode
        {
        case SpvOp.UConvert, SpvOp.SConvert:
            let res      = .word(at, 2)
            let src      = .word(at, 3)
            let lanes    = .elementCount(.ids[.word(at, 1)].type)
            let toWide   = .isWide(.ids[.word(at, 1)].type)
            let fromWide = .isWide(.ids[src].type)
            if toWide == fromWide
            {
                .emitCopy(.slotOf(res), .slotOf(src), .wordsOfValue(res))
            }
            else if toWide
            {
                .emitWide(opcode == SpvOp.UConvert ? Wide.ZeroExtend : Wide.SignExtend, .slotOf(res), .slotOf(src), .slotOf(src), lanes, 1)
            }
            else
            {
                .emitWide(Wide.Truncate, .slotOf(res), .slotOf(src), .slotOf(src), lanes, 1)
            }

            return true

        case SpvOp.ConvertSToF, SpvOp.ConvertUToF:
            let src = .word(at, 3)
            if not .isWide(.ids[src].type)
            {
                return false
            }

            .emitWide(opcode == SpvOp.ConvertSToF ? Wide.SToF : Wide.UToF,
                      .slotOf(.word(at, 2)),
                      .slotOf(src),
                      .slotOf(src),
                      .elementCount(.ids[src].type),
                      1)
            return true

        case SpvOp.ConvertFToS, SpvOp.ConvertFToU:
            let typeId = .word(at, 1)
            if not .isWide(.ids[typeId].type)
            {
                return false
            }

            let src = .word(at, 3)
            .emitWide(opcode == SpvOp.ConvertFToS ? Wide.FToS : Wide.FToU,
                      .slotOf(.word(at, 2)),
                      .slotOf(src),
                      .slotOf(src),
                      .elementCount(.ids[typeId].type),
                      1)
            return true

        case SpvOp.AtomicIIncrement, SpvOp.AtomicIDecrement, SpvOp.AtomicLoad,
             SpvOp.AtomicExchange, SpvOp.AtomicIAdd, SpvOp.AtomicISub, SpvOp.AtomicSMin,
             SpvOp.AtomicUMin, SpvOp.AtomicSMax, SpvOp.AtomicUMax, SpvOp.AtomicAnd,
             SpvOp.AtomicOr, SpvOp.AtomicXor, SpvOp.AtomicCompareExchange:
            if not .isWide(.ids[.word(at, 1)].type)
            {
                return false
            }

            var kind    = Atomic64Kind.Add
            var value   = 0_u32
            var compare = 0_u32
            switch opcode
            {
            case SpvOp.AtomicIIncrement: kind = .Inc
            case SpvOp.AtomicIDecrement: kind = .Dec
            case SpvOp.AtomicLoad:       kind = .Load
            case SpvOp.AtomicExchange:   kind = .Exch
            case SpvOp.AtomicIAdd:       kind = .Add
            case SpvOp.AtomicISub:       kind = .Sub
            case SpvOp.AtomicSMin:       kind = .SMin
            case SpvOp.AtomicUMin:       kind = .UMin
            case SpvOp.AtomicSMax:       kind = .SMax
            case SpvOp.AtomicUMax:       kind = .UMax
            case SpvOp.AtomicAnd:        kind = .And
            case SpvOp.AtomicOr:         kind = .Or
            case SpvOp.AtomicXor:        kind = .Xor
            default: kind = .Cas
            }

            if opcode == SpvOp.AtomicCompareExchange
            {
                value   = .slotOf(.word(at, 7))
                compare = .slotOf(.word(at, 8))
            }
            else if len > 6
            {
                value = .slotOf(.word(at, 6))
            }

            .op(.Atomic64)
            .emit(cast(u32, kind))
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(value)
            .emit(compare)
            return true

        case SpvOp.AtomicStore:
            if not .isWide(.ids[.word(at, 4)].type)
            {
                return false
            }

            .op(.Atomic64)
            .emit(cast(u32, Atomic64Kind.Store))
            .emit(0)
            .emit(.slotOf(.word(at, 1)))
            .emit(.slotOf(.word(at, 4)))
            .emit(0)
            return true

        case SpvOp.Select:
            let res = .word(at, 2)
            if not .isWide(.ids[.word(at, 1)].type)
            {
                return false
            }

            let cond  = .word(at, 3)
            let lanes = .elementCount(.ids[.word(at, 1)].type)
            let step  = .wordsOfValue(cond) == 1 and lanes > 1 ? 0_u32 : 1_u32
            for i in lanes
            {
                .op(.Select)
                .emit(.slotOf(res) + i * 2)
                .emit(.slotOf(cond) + i * step)
                .emit(.slotOf(.word(at, 4)) + i * 2)
                .emit(.slotOf(.word(at, 5)) + i * 2)
                .emit(2)
                .emit(0)
            }

            return true

        default:
            break
        }

        // Binary and unary operations on 64-bit operands.
        if len < 4 or not producesValue(cast(u32, opcode))
        {
            return false
        }

        let first = .word(at, 3)
        if first >= .ids.count or .ids[first].kind != .Value or not .isWide(.ids[first].type)
        {
            return false
        }

        switch opcode
        {
        case SpvOp.BitwiseAnd, SpvOp.BitwiseOr, SpvOp.BitwiseXor, SpvOp.Not, SpvOp.Bitcast,
             SpvOp.CopyLogical, SpvOp.CompositeConstruct, SpvOp.CompositeExtract,
             SpvOp.CompositeInsert, SpvOp.VectorShuffle, SpvOp.CopyObject,
             SpvOp.Phi, SpvOp.Load, SpvOp.AccessChain, SpvOp.InBoundsAccessChain,
             SpvOp.FunctionCall, SpvOp.ExtInst, SpvOp.VectorExtractDynamic,
             SpvOp.VectorInsertDynamic, SpvOp.ArrayLength, SpvOp.SampledImage, SpvOp.Image:
            return false

        default: break
        }

        let sub = wideOp(opcode, ref ok)
        if not ok
        {
            var message = String.from("unsupported 64-bit integer instruction ")
            message += spvOpName(cast(u32, opcode))
            fail rejection(message)
        }

        let lanes = .elementCount(.ids[first].type)
        if sub == Wide.Neg or sub == Wide.BitCount
        {
            .emitWide(sub, .slotOf(.word(at, 2)), .slotOf(first), .slotOf(first), lanes, 2)
            return true
        }

        let second  = .word(at, 4)
        var bStride = 2_u32
        if .wordsOfValue(second) == 1 and .elementCount(.ids[first].type) == 1
        {
            bStride = 1
        }
        else if not .isWide(.ids[second].type)
        {
            bStride = 1
        }

        .emitWide(sub, .slotOf(.word(at, 2)), .slotOf(first), .slotOf(second), lanes, bStride)
        return true
    }

    // Emits one instruction of a function body.
    mtd emitInstruction(at, len: u32, opcode: SpvOp) fail
    {
        let typed = try .emitTypedInstruction(at, len, opcode)
        if typed
        {
            return
        }

        let grouped = try .emitSubgroup(at, len, opcode)
        if grouped
        {
            return
        }

        let wide = try .emitWideInstruction(at, len, opcode)
        if wide
        {
            return
        }

        let binary = binaryIns(opcode)
        if binary != Ins.Nop
        {
            let res = .word(at, 2)
            .op(binary)
            .emit(.slotOf(res))
            .emit(.slotOf(.word(at, 3)))
            .emit(.slotOf(.word(at, 4)))
            .emit(.wordsOfValue(.word(at, 3)))
            return
        }

        let unary = unaryIns(opcode)
        if unary != Ins.Nop
        {
            let res = .word(at, 2)
            .op(unary)
            .emit(.slotOf(res))
            .emit(.slotOf(.word(at, 3)))
            .emit(unary == Ins.AnyOf or unary == Ins.AllOf ? .wordsOfValue(.word(at, 3)) : .wordsOfValue(res))
            return
        }

        switch opcode
        {
        case SpvOp.Line:
            .curFile = .ids[.word(at, 1)].index
            .curLine = .word(at, 2)

        case SpvOp.NoLine:
            .curLine = 0

        case SpvOp.Undef:
            .markUnset(.slotOf(.word(at, 2)), .wordsOfValue(.word(at, 2)))

        case SpvOp.Nop, SpvOp.Name, SpvOp.MemberName, SpvOp.Source,
             SpvOp.LifetimeStart, SpvOp.LifetimeStop, SpvOp.MemoryBarrier,
             SpvOp.Function, SpvOp.FunctionParameter, SpvOp.Phi:
            break

        case SpvOp.Label:
            let label = .word(at, 1)
            .ids[label].index = cast(u32, .mod.code.count)
            .curLabel         = label
            .curLine          = 0     // A line covers the rest of its block.
            while .mergeStack.count > 0 and .mergeStack.back() == label
            {
                .mergeStack.removeBack()
            }

            if .mod.tangled
            {
                .enterLoopBlock(at)
            }

        case SpvOp.SelectionMerge:
            .mergeStack.add(.word(at, 1))

        case SpvOp.LoopMerge:
            .mergeStack.add(.word(at, 1))

        case SpvOp.Variable:

            // A variable with an initializer runs it every time its function is entered.
            if len > 4
            {
                let id    = .word(at, 2)
                let words = .typeOf(.typeOf(.ids[id].type).elem).words
                .emitCopy(.ids[id].ptrW1, .slotOf(.word(at, 4)), words)
            }
            else if .mod.checked
            {
                let id = ref .ids[.word(at, 2)]
                .emit(cast(u32, Ins.Unset))
                .emit(id.ptrW1)
                .emit(.typeOf(.typeOf(id.type).elem).words)
            }

        case SpvOp.Load:
            try .emitLoad(at)

        case SpvOp.Store:
            try .emitStore(.word(at, 1), .word(at, 2))

        case SpvOp.CopyMemory:
            let dstPtr  = .ids[.word(at, 1)]
            let srcPtr  = .ids[.word(at, 2)]
            let pointee = .typeOf(dstPtr.type).elem
            if isExplicit(.typeOf(dstPtr.type).storage)
            {
                try .requireLayout(ref dstPtr, pointee)
            }

            if isExplicit(.typeOf(srcPtr.type).storage)
            {
                try .requireLayout(ref srcPtr, pointee)
            }

            let effects = .mod.sideEffects
            .mod.scratchWords = Math.max(.mod.scratchWords, .typeOf(pointee).words)
            .op(.CopyMem)
            .emit(dstPtr.slot)
            .emit(srcPtr.slot)
            .emit(pointee)
            .emit(dstPtr.mStride | (dstPtr.mRow ? 0x8000_0000 : 0))
            .emit(srcPtr.mStride | (srcPtr.mRow ? 0x8000_0000 : 0))
            .emit(isExplicit(.typeOf(dstPtr.type).storage) ? 1 : 0)
            .emit(isExplicit(.typeOf(srcPtr.type).storage) ? 1 : 0)
            if isLocalStorage(.typeOf(dstPtr.type).storage)
            {
                .mod.sideEffects = effects
            }

        case SpvOp.AccessChain, SpvOp.InBoundsAccessChain, SpvOp.PtrAccessChain:
            try .emitChain(at, len)

        case SpvOp.PtrEqual, SpvOp.PtrNotEqual, SpvOp.PtrDiff:
            try .emitPointerCompare(at, opcode)

        case SpvOp.CopyObject:
            let res = .word(at, 2)
            let src = .ids[.word(at, 3)]
            if .typeOf(src.type).kind == .Pointer
            {
                let dst = ref .ids[res]
                dst.slot      = src.slot
                dst.ptrStatic = src.ptrStatic
                dst.ptrW0     = src.ptrW0
                dst.ptrW1     = src.ptrW1
                dst.descVar   = src.descVar
                dst.descArray = src.descArray
                dst.mStride   = src.mStride
                dst.mRow      = src.mRow
            }
            else if not .forwardValue(res, .word(at, 3), 0)
            {
                .emitCopy(.slotOf(res), src.slot, .wordsOfValue(res))
            }

        case SpvOp.ArrayLength:
            let ptr     = .ids[.word(at, 3)]
            let structT = .typeOf(.typeOf(ptr.type).elem)
            let member  = ref .mod.members[structT.first + .word(at, 4)]
            .op(.ArrayLen)
            .emit(.slotOf(.word(at, 2)))
            .emit(ptr.slot)
            .emit(member.offset)
            .emit(.typeOf(member.type).arrayStride)

        case SpvOp.CompositeConstruct:
            let res    = .word(at, 2)
            var offset = 0_u32
            var all    = true
            for i in len - 3
            {
                all = all and .ids[.word(at, 3 + i)].isConst
            }

            for i in len - 3
            {
                let part  = .word(at, 3 + i)
                let count = .wordsOfValue(part)
                if all
                {
                    // Every part is a constant: the result is one, and starts with its value.
                    .copyTemplate(.slotOf(res) + offset, .slotOf(part), count)
                }
                else
                {
                    .emitCopy(.slotOf(res) + offset, .slotOf(part), count)
                }

                offset += count
            }

            .ids[res].isConst = all

        case SpvOp.CompositeExtract:
            let res    = .word(at, 2)
            let src    = .word(at, 3)
            var offset = 0_u32
            discard .compositeOffset(.ids[src].type, at, 4, len, ref offset)
            if not .forwardValue(res, src, offset)
            {
                .emitCopy(.slotOf(res), .slotOf(src) + offset, .wordsOfValue(res))
            }

        case SpvOp.CompositeInsert:
            let res       = .word(at, 2)
            let object    = .word(at, 3)
            let composite = .word(at, 4)
            var offset    = 0_u32
            discard .compositeOffset(.ids[composite].type, at, 5, len, ref offset)
            .emitCopy(.slotOf(res), .slotOf(composite), .wordsOfValue(res))
            .emitCopy(.slotOf(res) + offset, .slotOf(object), .wordsOfValue(object))

        case SpvOp.VectorShuffle:
            let res    = .word(at, 2)
            let first  = .word(at, 3)
            let second = .word(at, 4)
            let count1 = .wordsOfValue(first)
            let total  = len - 5

            // One run of one source is the source itself.
            let sel0 = .word(at, 5)
            if sel0 != NoValue
            {
                var whole = true
                for k in total
                {
                    whole = whole and .word(at, 5 + k) == sel0 + k and (sel0 < count1) == (sel0 + k < count1)
                }

                if whole and (sel0 < count1 ? .forwardValue(res, first, sel0) : .forwardValue(res, second, sel0 - count1))
                {
                    return
                }
            }

            var i = 0_u32
            while i < total
            {
                let sel = .word(at, 5 + i)
                if sel == NoValue
                {
                    i += 1
                    continue
                }

                let src = sel < count1 ? .slotOf(first) + sel : .slotOf(second) + sel - count1

                // Merge a run of consecutive components of the same source.
                var run = 1_u32
                while i + run < total
                {
                    let next = .word(at, 5 + i + run)
                    if next != sel + run or (sel < count1 and next >= count1)
                    {
                        break
                    }

                    run += 1
                }

                .emitCopy(.slotOf(res) + i, src, run)
                i += run
            }

        case SpvOp.VectorExtractDynamic:
            .op(.ExtractDyn)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(.slotOf(.word(at, 4)))
            .emit(.wordsOfValue(.word(at, 3)))

        case SpvOp.VectorInsertDynamic:
            .op(.InsertDyn)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(.slotOf(.word(at, 4)))
            .emit(.slotOf(.word(at, 5)))
            .emit(.wordsOfValue(.word(at, 3)))

        case SpvOp.Select:
            let res  = .word(at, 2)
            let cond = .word(at, 3)
            let n    = .wordsOfValue(res)
            .op(.Select)
            .emit(.slotOf(res))
            .emit(.slotOf(cond))
            .emit(.slotOf(.word(at, 4)))
            .emit(.slotOf(.word(at, 5)))
            .emit(n)
            .emit(.wordsOfValue(cond) == 1 and n > 1 ? 0 : 1)

        case SpvOp.BitFieldInsert:
            .op(.BitInsert)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(.slotOf(.word(at, 4)))
            .emit(.slotOf(.word(at, 5)))
            .emit(.slotOf(.word(at, 6)))
            .emit(.wordsOfValue(.word(at, 2)))

        case SpvOp.BitFieldSExtract, SpvOp.BitFieldUExtract:
            .op(opcode == SpvOp.BitFieldSExtract ? Ins.BitExtractS : Ins.BitExtractU)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(.slotOf(.word(at, 4)))
            .emit(.slotOf(.word(at, 5)))
            .emit(.wordsOfValue(.word(at, 2)))

        case SpvOp.VectorTimesScalar, SpvOp.MatrixTimesScalar:
            .op(.VecScalar)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(.slotOf(.word(at, 4)))
            .emit(.wordsOfValue(.word(at, 2)))

        case SpvOp.VectorTimesMatrix:
            let matrix = .typeOf(.ids[.word(at, 4)].type)
            .op(.VecMat)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(.slotOf(.word(at, 4)))
            .emit(matrix.count)
            .emit(.typeOf(matrix.elem).count)

        case SpvOp.MatrixTimesVector:
            let matrix = .typeOf(.ids[.word(at, 3)].type)
            .op(.MatVec)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(.slotOf(.word(at, 4)))
            .emit(matrix.count)
            .emit(.typeOf(matrix.elem).count)

        case SpvOp.MatrixTimesMatrix:
            let left  = .typeOf(.ids[.word(at, 3)].type)
            let right = .typeOf(.ids[.word(at, 4)].type)
            .op(.MatMat)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(.slotOf(.word(at, 4)))
            .emit(left.count)
            .emit(.typeOf(left.elem).count)
            .emit(right.count)

        case SpvOp.OuterProduct:
            .op(.Outer)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(.slotOf(.word(at, 4)))
            .emit(.wordsOfValue(.word(at, 3)))
            .emit(.wordsOfValue(.word(at, 4)))

        case SpvOp.Transpose:
            let matrix = .typeOf(.ids[.word(at, 3)].type)
            .op(.Transpose)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(matrix.count)
            .emit(.typeOf(matrix.elem).count)

        case SpvOp.Dot:
            .op(.Dot)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(.slotOf(.word(at, 4)))
            .emit(.wordsOfValue(.word(at, 3)))

        case SpvOp.DPdx, SpvOp.DPdxFine, SpvOp.DPdy, SpvOp.DPdyFine, SpvOp.Fwidth,
             SpvOp.FwidthFine, SpvOp.DPdxCoarse, SpvOp.DPdyCoarse, SpvOp.FwidthCoarse:
            var kind = 0_u32
            switch opcode
            {
            case SpvOp.DPdx, SpvOp.DPdxFine:     kind = 0
            case SpvOp.DPdy, SpvOp.DPdyFine:     kind = 1
            case SpvOp.Fwidth, SpvOp.FwidthFine: kind = 2
            case SpvOp.DPdxCoarse:               kind = 3
            case SpvOp.DPdyCoarse:               kind = 4
            default: kind = 5
            }

            .shareValue(.slotOf(.word(at, 3)), .wordsOfValue(.word(at, 3)))
            .op(.Deriv)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(.wordsOfValue(.word(at, 3)))
            .emit(kind)

        case SpvOp.ControlBarrier:
            .op(.Barrier)

        case SpvOp.AtomicIIncrement, SpvOp.AtomicIDecrement, SpvOp.AtomicLoad:
            .op(opcode == SpvOp.AtomicIIncrement ? Ins.AtomicInc : opcode == SpvOp.AtomicIDecrement ? Ins.AtomicDec : Ins.AtomicLoad)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))

        case SpvOp.AtomicStore:
            .op(.AtomicStore)
            .emit(.slotOf(.word(at, 1)))
            .emit(.slotOf(.word(at, 4)))

        case SpvOp.AtomicCompareExchange:
            .op(.AtomicCas)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(.slotOf(.word(at, 8)))
            .emit(.slotOf(.word(at, 7)))

        case SpvOp.AtomicExchange, SpvOp.AtomicIAdd, SpvOp.AtomicISub,
             SpvOp.AtomicSMin, SpvOp.AtomicUMin, SpvOp.AtomicSMax,
             SpvOp.AtomicUMax, SpvOp.AtomicAnd, SpvOp.AtomicOr, SpvOp.AtomicXor:
            var ins = Ins.AtomicAdd
            switch opcode
            {
            case SpvOp.AtomicExchange: ins = .AtomicExch
            case SpvOp.AtomicIAdd:     ins = .AtomicAdd
            case SpvOp.AtomicISub:     ins = .AtomicSub
            case SpvOp.AtomicSMin:     ins = .AtomicSMin
            case SpvOp.AtomicUMin:     ins = .AtomicUMin
            case SpvOp.AtomicSMax:     ins = .AtomicSMax
            case SpvOp.AtomicUMax:     ins = .AtomicUMax
            case SpvOp.AtomicAnd:      ins = .AtomicAnd
            case SpvOp.AtomicOr:       ins = .AtomicOr
            default: ins = .AtomicXor
            }

            .op(ins)
            .emit(.slotOf(.word(at, 2)))
            .emit(.slotOf(.word(at, 3)))
            .emit(.slotOf(.word(at, 6)))

        case SpvOp.ExtInst:
            if .word(at, 3) != .glslSet
            {
                fail reject("unsupported extended instruction set")
            }

            let glslOp = .word(at, 4)
            if glslOp >= cast(u32, GlslOp.InterpolateAtCentroid) and glslOp <= cast(u32, GlslOp.InterpolateAtOffset)
            {
                try .checkInterpolant(.word(at, 5), .word(at, 2))
            }

            .op(.ExtInst)
            .emit(.slotOf(.word(at, 2)))
            .emit(glslOp)
            .emit(.wordsOfValue(.word(at, 2)))
            .emit(len - 5)
            for i in len - 5
            {
                let arg = .word(at, 5 + i)
                .emit(.slotOf(arg))
                .emit(.wordsOfValue(arg))
            }

        case SpvOp.Image:
            .emitCopy(.slotOf(.word(at, 2)), .slotOf(.word(at, 3)), 2)

        case SpvOp.SampledImage:
            .emitCopy(.slotOf(.word(at, 2)), .slotOf(.word(at, 3)), 2)
            .emitCopy(.slotOf(.word(at, 2)) + 2, .slotOf(.word(at, 4)), 2)

        case SpvOp.ImageSampleImplicitLod, SpvOp.ImageSampleExplicitLod,
             SpvOp.ImageSampleDrefImplicitLod, SpvOp.ImageSampleDrefExplicitLod,
             SpvOp.ImageSampleProjImplicitLod, SpvOp.ImageSampleProjExplicitLod,
             SpvOp.ImageSampleProjDrefImplicitLod, SpvOp.ImageSampleProjDrefExplicitLod,
             SpvOp.ImageFetch, SpvOp.ImageGather, SpvOp.ImageDrefGather, SpvOp.ImageRead,
             SpvOp.ImageWrite, SpvOp.ImageQuerySizeLod, SpvOp.ImageQuerySize,
             SpvOp.ImageQueryLod, SpvOp.ImageQueryLevels, SpvOp.ImageQuerySamples:
            if opcode == SpvOp.ImageWrite
            {
                .mod.sideEffects = true
            }

            try .emitImage(at, len, opcode)

        case SpvOp.ImageTexelPointer:
            try .emitTexelPointer(at)

        case SpvOp.ImageSparseSampleImplicitLod, SpvOp.ImageSparseSampleExplicitLod,
             SpvOp.ImageSparseSampleDrefImplicitLod, SpvOp.ImageSparseSampleDrefExplicitLod,
             SpvOp.ImageSparseFetch, SpvOp.ImageSparseGather,
             SpvOp.ImageSparseDrefGather, SpvOp.ImageSparseRead:
            try .emitSparse(at, len, opcode)

        case SpvOp.ImageSparseTexelsResident:
            .emitTexelsResident(at)

        case SpvOp.FunctionCall:
            let callee = .ids[.word(at, 3)].index
            let info   = ref .mod.functions[callee]
            let res    = .word(at, 2)
            .op(.Call)
            .callPatches.add({cast(u32, .mod.code.count), callee})
            .emit(0)
            .emit(.typeOf(info.returnType).kind == .Void ? NoValue : .slotOf(res))
            .emit(len - 4)
            for i in len - 4
            {
                .emit(info.params[i])
                .emit(.slotOf(.word(at, 4 + i)))
                .emit(info.paramWords[i])
            }

        case SpvOp.Return:
            .op(.Ret)

        case SpvOp.ReturnValue:
            .op(.RetVal)
            .emit(.slotOf(.word(at, 1)))
            .emit(.wordsOfValue(.word(at, 1)))

        case SpvOp.Branch:

            // A branch to the block that follows only needs the moves of its edge.
            let target = .word(at, 1)
            let next   = at + len
            if (.words[next] & 0xFFFF) == cast(u32, SpvOp.Label) and
               .word(next, 1) == target and
               .edge(target) == 0
            {
                break
            }

            .emitBranch(target)

        case SpvOp.BranchConditional:
            .op(.BrCond)
            .emit(.slotOf(.word(at, 1)))
            .patches.add({cast(u32, .mod.code.count), .word(at, 2)})
            .emit(0)
            .emit(.edge(.word(at, 2)))
            .patches.add({cast(u32, .mod.code.count), .word(at, 3)})
            .emit(0)
            .emit(.edge(.word(at, 3)))

        case SpvOp.Switch:
            let cases = (len - 3) / 2
            .op(.Switch)
            .emit(.slotOf(.word(at, 1)))
            .emit(cases)
            .patches.add({cast(u32, .mod.code.count), .word(at, 2)})
            .emit(0)
            .emit(.edge(.word(at, 2)))
            for i in cases
            {
                let target = .word(at, 4 + i * 2)
                .emit(.registerWord(.ids[.word(at, 1)].type, .word(at, 3 + i * 2)))
                .patches.add({cast(u32, .mod.code.count), target})
                .emit(0)
                .emit(.edge(target))
            }

        case SpvOp.Kill, SpvOp.TerminateInvocation:
            .usesDiscard = true
            if .mergeStack.count > 0
            {
                .op(.Demote)
                .emitBranch(.mergeStack.back())
            }
            else
            {
                .op(.Terminate)
            }

        case SpvOp.DemoteToHelperInvocation:
            .usesDiscard = true
            .emitDemote()

        case SpvOp.IsHelperInvocationEXT:
            .op(.IsHelper)
            .emit(.slotOf(.word(at, 2)))

        case SpvOp.Unreachable:
            .op(.Terminate)

        case SpvOp.EmitMeshTasksEXT, SpvOp.SetMeshOutputsEXT:
            .emitMeshInstruction(at, len, opcode)

        default:
            if isRayOp(cast(u32, opcode))
            {
                .emitRay(at, len, opcode)
                break
            }

            try .unsupportedOp(cast(u32, opcode))
        }
    }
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

            leaf.isFloat = .typeOf(scalar).kind == .Float
            leaf.kind    = .componentKind(scalar)
            if .typeOf(scalar).bits == 64
            {
                // The words of the components, two for each.
                leaf.isFloat = false
                leaf.kind    = leaf.kind == .Float ? .Uint : leaf.kind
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
            entry.id                 = decl.function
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
