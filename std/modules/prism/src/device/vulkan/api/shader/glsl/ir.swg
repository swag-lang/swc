#global internal
#global namespace Vulkan.Shader.Glsl

using Core

// Names one thing an instruction operand can designate.
//
// The top bits hold the kind and the rest an index, so an operand says what it names without a
// lookup. An id without a kind is a value or a label of the function that holds the instruction.
// Types and constants live in tables that are frozen while function bodies compile on several
// threads: what a body adds goes to an overlay table of its own, marked by [[RefOverlay]], and
// [[ShaderModule.merge]] renames it.
alias Ref = u32

const RefKindMask  = 0x6000_0000_u32
const RefIndexMask = 0x1FFF_FFFF_u32
const RefLocal     = 0x0000_0000_u32     // Value, parameter, variable or label of the function.
const RefType      = 0x2000_0000_u32     // Entry of a type table.
const RefConstant  = 0x4000_0000_u32     // Entry of a constant table.
const RefGlobal    = 0x6000_0000_u32     // Entry of [[ShaderModule.globals]]: a variable, a function or an instruction set.
const RefOverlay   = 0x8000_0000_u32     // The type or constant is in the overlay table of the function.
const NoRef        = 0_u32     // Names nothing: local ids start at one.

#[Swag.Inline]
{
    func refIndex(id: Ref)->u32    => id & RefIndexMask
    func isLocal(id: Ref)->bool    => id & RefKindMask == RefLocal
    func isConstant(id: Ref)->bool => id & RefKindMask == RefConstant
    func isGlobal(id: Ref)->bool   => id & RefKindMask == RefGlobal
}

// Words of SPIR-V instructions whose ids are [[Ref]] values, in SPIR-V order: the first word
// holds the count and the opcode, then the result type, the result and the operands.
//
// The final writer only renames the ids, so an instruction is encoded once.
struct WordBuffer
{
    words: Array!{u32}
}

impl WordBuffer
{
    #[Swag.Inline]
    {
        // Starts an instruction of `count` words and returns the place of its operands.
        mtd begin(op: SpvOp, count: u64)->[*] u32
            where ends .words
        {
            let result = .words.emplaceAddress(cast(u32, count))
            result[0] = (cast(u32, count) << 16) | cast(u32, op)
            return result + 1
        }

        mtd add(op: SpvOp)
            where ends .words
        {
            discard .begin(op, 1)
        }

        mtd add(op: SpvOp, a: u32)
            where ends .words
        {
            let at = .begin(op, 2)
            at[0] = a
        }

        mtd add(op: SpvOp, a, b: u32)
            where ends .words
        {
            let at = .begin(op, 3)
            at[0] = a
            at[1] = b
        }

        mtd add(op: SpvOp, a, b, c: u32)
            where ends .words
        {
            let at = .begin(op, 4)
            at[0] = a
            at[1] = b
            at[2] = c
        }

        mtd add(op: SpvOp, a, b, c, d: u32)
            where ends .words
        {
            let at = .begin(op, 5)
            at[0] = a
            at[1] = b
            at[2] = c
            at[3] = d
        }

        mtd add(op: SpvOp, a, b, c, d, e: u32)
            where ends .words
        {
            let at = .begin(op, 6)
            at[0] = a
            at[1] = b
            at[2] = c
            at[3] = d
            at[4] = e
        }
    }

    // Appends an instruction whose operands are `head` then `tail`.
    mtd addList(op: SpvOp, head: [..] const u32, tail: [..] const u32)
        where ends .words
    {
        let at = .begin(op, 1 + head.count + tail.count)
        Memory.copy(at, head.buffer, head.count * #sizeof(u32))
        Memory.copy(at + head.count, tail.buffer, tail.count * #sizeof(u32))
    }
}

// A decoration of a value, a variable or a function: `operand` is read when the decoration takes one.
struct Decoration
{
    target:     Ref
    kind:       SpvDecoration
    operand:    u32
    hasOperand: bool
}

// The debug name of a value or variable of a function.
struct LocalName
{
    id:   Ref
    name: NameId
}

// A compiled function: its instructions as [[WordBuffer]] words.
//
// `code` starts with the label of the first block and ends with the last terminator. The
// `OpVariable` instructions stay apart in `variables`, and the writer places them after the first
// label. `OpFunction`, its parameters and `OpFunctionEnd` are implied by the other fields.
struct FunctionIr
{
    name:         NameId
    worker:       u32        // The worker whose tables its code names, until they are merged.
    globalId:     Ref        // Its entry of [[ShaderModule.globals]].
    type:         TypeId     // The `OpTypeFunction`.
    returnType:   TypeId
    parameters:   Array!{Ref}     // Local ids of the parameters; the function type holds their types.
    variables:    WordBuffer
    code:         WordBuffer
    decorations:  Array!{Decoration}
    names:        Array!{LocalName}
    capabilities: Array!{u32}     // What its instructions need beyond their types, without duplicates.
    calls:        Array!{u32}     // Index in [[ShaderModule.functions]] of each function called, without duplicates.
    idCount:      u32 = 1         // The next free local id.
    defined:      bool            // Whether a body was compiled.
    reachable:    bool            // Whether an entry point calls it; the others are not written.
}

impl FunctionIr
{
    #[Swag.Inline]
    mtd newId()->Ref
    {
        let result = .idCount
        .idCount += 1
        return result
    }

    // Declares what an instruction of the function needs from the device.
    mtd need(capability: SpvCapability)
        where ends .capabilities
    {
        .capabilities.addOnce(cast(u32, capability))
    }

    // Empties the function and keeps its storage.
    mtd reset()
    {
        .name       = 0
        .globalId   = NoRef
        .type       = 0
        .returnType = 0
        .reachable  = false
        .clearCode()
    }

    // Empties the body.
    mtd clearCode()
    {
        .parameters.clear()
        .variables.words.clear()
        .code.words.clear()
        .decorations.clear()
        .names.clear()
        .capabilities.clear()
        .calls.clear()
        .idCount = 1
        .defined = false
    }
}

// What an entry of [[ShaderModule.globals]] is.
enum GlobalKind: u8
{
    Variable
    Function       // `index` is its place in [[ShaderModule.functions]].
    ExtInstSet     // GLSL.std.450.
    SourceFile     // The name of the shader, for the lines of the debug information.
}

const Unassigned = Swag.U32.Max     // A set, binding or location the shader does not state.

// A module-level variable, function or instruction set.
struct Global
{
    kind:    GlobalKind
    storage: SpvStorage
    used:    bool     // Set by the writer when a reachable function names it.
    // An index that is not constant chooses its element: `[]` stays without a size. The threads that
    // compile bodies only ever store `true`, and it is read once they have all finished.
    isIndexed:       bool
    isBlock:         bool            // The variable is an interface block, or an array of them.
    flags:           MemberFlags     // Qualifiers of the variable. Those of a block are on its members.
    name:            NameId          // Variable name; zero for a block without an instance name.
    type:            TypeId          // Type of the value, with its explicit layout; the pointer type is `pointerType`.
    pointerType:     TypeId
    initializer:     Ref     // Constant initializer, or [[NoRef]].
    index:           u32
    set:             u32 = Unassigned
    binding:         u32 = Unassigned
    location:        u32 = Unassigned
    component:       u32 = Unassigned
    blendIndex:      u32 = Unassigned     // `layout(index)` of a fragment output.
    inputAttachment: u32 = Unassigned
    builtIn:         u32 = Unassigned     // `SpvBuiltIn` of a built-in variable that is no block.
}

// A global variable whose initializer the entry function stores before anything else.
struct GlobalInitializer
{
    target: Ref     // The variable.
    type:   TypeId
    value:  Ref     // The value when it is constant, else [[NoRef]].
    token:  u32     // First token of the initializer.
}

// From which token on `OpLine` names another file.
struct LineFile
{
    at: u32
    id: Ref     // Its global, or that of the shader.
}

// The `layout` qualifiers that speak of the whole stage.
struct StageLayout
{
    entry:              Ref     // The global of the entry function, or [[NoRef]].
    localSize:          [3] u32     = [1, 1, 1]
    statedSizes:        u32     // One bit for each axis whose size the shader states.
    localSizeIds:       [3] u32     = [Unassigned, Unassigned, Unassigned]     // Specialization constant ids.
    inputPrimitive:     Word
    outputPrimitive:    Word
    spacing:            Word
    vertexOrder:        Word
    hasPushConstants:   bool
    depth:              Word
    vertices:           u32     // Vertices a control shader, a geometry shader or a mesh shader writes, at most.
    primitives:         u32
    invocations:        u32         = 1
    hasVertices:        bool
    pointMode:          bool
    earlyFragmentTests: bool
    postDepthCoverage:  bool
    pixelCenterInteger: bool
    uniformRules:       LayoutRules = .Std140     // Defaults of the blocks that follow.
    bufferRules:        LayoutRules = .Std430
    uniformRowMajor:    bool
    bufferRowMajor:     bool
}

// A shader between its front end and the SPIR-V words.
struct ShaderModule
{
    stage:          Stage
    layout:         StageLayout
    types:          TypeTable
    constants:      ConstantTable
    globals:        Array!{Global}
    functions:      Array!{FunctionIr}     // The first `functionCount` are those of the shader; the rest is storage kept for later.
    functionCount:  u32
    decorations:    Array!{Decoration}     // Further decorations of globals and constants.
    names:          Array!{LocalName}      // Names of specialization constants.
    initializers:   Array!{GlobalInitializer}
    entryFunction:  u32                  // Its place in `functions`.
    extInstSet:     Ref                  // The global of GLSL.std.450.
    sourceFile:     Ref                  // The global of the shader itself, for the lines of the debug information.
    files:          Array!{LineFile}     // The files that `#line` names, in the order of the text.
    hasLines:       bool                 // The bodies mark where lines start.
    firstInvariant: u32                  // Place in `globals` of the first variable that `#pragma STDGL invariant(all)` precedes.
    capabilities:   Array!{u32}          // Declared by the front end; the writer adds those types and instructions imply.
    extensions:     Array!{string}       // SPIR-V extensions that no capability implies, without duplicates.
    executionModes: WordBuffer           // `OpExecutionMode` instructions whose first operand is the entry function.
}

impl ShaderModule
{
    // Adds `entry` and returns its [[Ref]].
    mtd addGlobal(entry: Global)->Ref
        where ends .globals
    {
        .globals.add(entry)
        return RefGlobal | cast(u32, .globals.count - 1)
    }

    // Adds a variable that holds a value of `type`.
    mtd addVariable(name: NameId, storage: SpvStorage, type: TypeId)->Ref
        where ends .globals
        where ends .types.types
    {
        let pointerType = .types.pointer(storage, type)
        return .addGlobal({kind: .Variable, storage: storage, name: name, type: type, pointerType: pointerType})
    }

    // Changes the type of the value of a variable.
    mtd retype(id: Ref, type: TypeId)
        where ends .types.types
    {
        let variable = .globalAt(id)
        variable.type        = type
        variable.pointerType = .types.pointer(variable.storage, type)
    }

    // Adds an empty function, in storage a previous shader left, and returns its place.
    mtd addFunction()->u32
        where ends .functions
    {
        if .functionCount == .functions.count
        {
            .functions.add(FunctionIr{})
        }

        .functions[.functionCount].reset()
        .functionCount += 1
        return .functionCount - 1
    }

    // Empties the module for a shader of `stage`, and keeps its storage.
    mtd reset(stage: Stage)
        where ends .constants.constants
        where ends .constants.parts
        where ends .globals
        where ends .types.types
    {
        .stage  = stage
        .layout = {}
        .types.reset()
        .constants.reset()
        .globals.clear()
        .functionCount = 0
        .decorations.clear()
        .names.clear()
        .initializers.clear()
        .entryFunction = 0
        .extInstSet    = .addGlobal({kind: .ExtInstSet})
        .sourceFile    = .addGlobal({kind: .SourceFile})
        .files.clear()
        .hasLines       = false
        .firstInvariant = Unassigned
        .capabilities.clear()
        .extensions.clear()
        .executionModes.words.clear()
    }

    #[Swag.Inline]
    mtd const globalAt(id: Ref)->*const Global => ref .globals[refIndex(id)]

    #[Swag.Inline]
    mtd globalAt(id: Ref)->*Global => ref .globals[refIndex(id)]

    // Returns the global of the file that holds the token `at`.
    mtd const fileAt(at: u32)->Ref
    {
        var result = .sourceFile
        for file in .files where file.at <= at
        {
            result = file.id
        }

        return result
    }

    // Sets [[FunctionIr.reachable]] on the functions the entry point calls, itself included.
    mtd markReachable()
    {
        for index in .functionCount
        {
            .functions[index].reachable = false
        }

        .markCallees(.entryFunction)
    }

    private mtd markCallees(function: u32)
    {
        let code = ref .functions[function]
        code.reachable = true
        for callee in code.calls where not .functions[callee].reachable
        {
            .markCallees(callee)
        }
    }
}
