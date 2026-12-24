#global internal
#global namespace Vulkan.Shader.Glsl

using Core

// What the optimizer knows about an id of the function it works on.
#[Swag.EnumFlags]
enum IdFlags: u8
{
    NoContraction
    NonUniform
    Variable         // A variable: `info` is its place in [[Optimizer.variables]].
    Parameter        // A parameter: `info` is its type.
    Chain            // An access chain into a variable that is not in memory: `info` is its place in `input`.
    SampledImage     // The result of `OpSampledImage`, which only its own block can use.
    Whole            // The whole of a composite is needed, not some of its members.
    Live
}

// What callers need to know about a function that has been optimized.
struct FunctionSummary
{
    visited:     bool
    returnsOnce: bool     // It returns in one place, the last one, outside of any loop or switch.
    terminates:  bool     // It can discard the fragment.
    simple:      bool     // It has one block.
    size:        u32      // Instructions.
    sites:       u32      // Calls to it in the whole module.
    returnLabel: Ref      // The block of the single return.
}

// Rewrites a module into an equivalent one that does less.
//
// Functions are processed from the callees to the callers. Each one goes once through five steps, all
// close to linear:
//
// 1. `inline`: copy the bodies of its small or single-use callees in place of the calls.
// 2. `flow`: split the words in blocks, find the edges and the dominators.
// 3. `variables`: choose the local variables that need no memory and place their phis.
// 4. `rewrite`: walk the blocks once, with the values of variables, constant folding, algebraic
//    simplification, value numbering, removal of redundant loads and of dead branches.
// 5. `finish`: drop what nothing uses, join blocks and write the words back.
//
// A block follows its dominators in the words of a function, and only a loop goes back: a body that
// breaks this rule is left as it is.
//
// Storage is reused from one function to the next and from one module to the next.
struct Optimizer
{
    late module:    *ShaderModule
    late types:     *TypeTable
    late constants: *ConstantTable
    late code:      *FunctionIr
    level:          OptimizationLevel
    glslSet:        Ref

    summaries:    Array!{FunctionSummary}
    order:        Array!{u32}     // Functions, callees first.
    globalTraits: Array!{GlobalTraits}
    leafCounts:   Array!{u32}     // By type index: see [[Optimizer.leafCount]].

    input:  Array!{u32}     // The words being read.
    output: Array!{u32}     // The words being written.

    // By local id.
    replace: Array!{Ref}     // The value that stands for the id, itself by default.
    places:  Array!{u32}     // The place of the instruction in `output`, or the block of a label. Zero without one.
    info:    Array!{u32}
    flags:   Array!{IdFlags}

    // Flow.
    blocks:    Array!{Block}
    edges:     Array!{u32}      // Target block of each edge, grouped by source.
    edgeSlots: Array!{u32}      // Place of each edge among the predecessors of its target.
    preds:     Array!{u32}      // Source block of each edge, grouped by target.
    predLive:  Array!{bool}     // Whether the walk found the edge possible.
    frontier:  Array!{FrontierLink}
    stack:     Array!{u32}

    // Variables.
    variables:    Array!{Variable}
    leaves:       Array!{Leaf}
    events:       Array!{LeafEvent}
    sorted:       Array!{LeafEvent}
    phis:         Array!{LeafPhi}
    phiArguments: Array!{Ref}
    blockMarks:   Array!{BlockMarks}

    // Rewriting.
    work:       Array!{u32}
    written:    Array!{WrittenBlock}
    scopes:     Array!{RewriteScope}
    undo:       Array!{UndoEntry}
    values:     Array!{ValueEntry}
    valueHeads: Array!{u32}
    valueShift: u32
    epochs:     [MemoryGroupCount] u32
    nextEpoch:  u32
    blockEpoch: u32             // Changes with the block and its side effects.
    current:    u32             // The block being rewritten.
    phiPlaces:  Array!{u32}     // Places in `output` of the phis.

    // Finishing.
    worklist: Array!{u32}
    targets:  Array!{u32}
}

impl Optimizer
{
    // Optimizes `module` in place, reusing the storage of the previous call. The result does not
    // depend on the number of threads.
    mtd run(module: *ShaderModule, level: OptimizationLevel)
        where .constants keeps module
        where .module keeps module
        where .types keeps module
        where ends .globalTraits
        where ends .order
        where ends .summaries
    {
        if level == .None or not module.functionCount
        {
            return
        }

        .module    = module
        .types     = ref module.types
        .constants = ref module.constants
        .level     = level
        .glslSet   = module.extInstSet

        .describeGlobals()
        .leafCounts.clear()
        .orderFunctions()
        for function in .order
        {
            .optimizeFunction(function)
        }

        .dropFunctions()
    }

    // Lists the functions the entry point reaches, callees first, and counts the calls.
    private mtd orderFunctions()
    {
        .order.clear()
        .summaries.clear()
        .summaries.resize(.module.functionCount)
        .visitFunction(.module.entryFunction)
    }

    private mtd visitFunction(function: u32)
    {
        .summaries[function].visited = true
        let code = ref .module.functions[function]
        for callee in code.calls
        {
            if not .summaries[callee].visited
            {
                .visitFunction(callee)
            }
        }

        .order.add(function)
        if not code.calls.count
        {
            return
        }

        let words = code.code.words.storage()
        for var at = 0_u32; at < code.code.words.count; at += words[at] >> 16
        {
            if words[at] & 0xFFFF == cast(u32, SpvOp.FunctionCall)
            {
                .summaries[.calleeOf(words + at)].sites += 1
            }
        }
    }

    // Returns the function an `OpFunctionCall` calls.
    #[Swag.Inline]
    mtd const calleeOf(call: [*] const u32)->u32 => .module.globals[refIndex(call[3])].index

    private mtd optimizeFunction(function: u32)
    {
        .code = ref .module.functions[function]
        if not .code.code.words.count
        {
            return
        }

        let sizes = FunctionSizes.of(.code)
        .resetIds(.code.idCount)
        .readInput()
        if .readBlocks()
        {
            .findDominators()
            .placeVariables()
            .rewrite()
            .finish(ref .summaries[function])
            return
        }

        // The words are not in the order the steps rely on.
        sizes.restore(.code)
        .summaries[function].returnsOnce = false
        .summaries[function].size        = Swag.U32.Max
    }

    // Keeps what the entry point still calls.
    private mtd dropFunctions()
    {
        for index in .module.functionCount
        {
            .module.functions[index].reachable = false
        }

        .module.functions[.module.entryFunction].reachable = true
        for function in .order.reversed() where .module.functions[function].reachable
        {
            for callee in .module.functions[function].calls
            {
                .module.functions[callee].reachable = true
            }
        }
    }

    // Ids.

    // Makes `count` ids that stand for themselves.
    private mtd resetIds(count: u32)
    {
        .replace.clear()
        .places.clear()
        .info.clear()
        .flags.clear()
        .addIds(count)
    }

    // Extends the arrays indexed by id with `count` new ones.
    mtd addIds(count: u32)
        where ends .flags
        where ends .info
        where ends .places
        where ends .replace
    {
        let first  = cast(u32, .replace.count)
        let values = .replace.emplaceAddress(count)
        fillIndices(values, first, count)
        Memory.clear(.places.emplaceAddress(count), count * #sizeof(u32))
        Memory.clear(.info.emplaceAddress(count), count * #sizeof(u32))
        Memory.clear(.flags.emplaceAddress(count), count * #sizeof(IdFlags))
    }

    // Returns a new local id.
    mtd newId()->Ref
        where ends .flags
        where ends .info
        where ends .places
        where ends .replace
    {
        .addIds(1)
        return .code.newId()
    }

    #[Swag.Inline]
    {
        // Returns the value that stands for `id` while the blocks are rewritten.
        mtd const mapped(id: Ref)->Ref => isLocal(id) ? .replace[id] : id

        // Returns the words of the instruction that defines `id`. An id without one gets a label,
        // which no pattern looks for.
        mtd const definition(id: Ref)->[*] const u32 => .output.storage() + (isLocal(id) ? .places[id] : 0)

        // Returns the opcode of the instruction that defines `id`.
        mtd const definingOp(id: Ref)->SpvOp => cast(SpvOp, .definition(id)[0] & 0xFFFF)
    }

    // Returns the value that finally stands for `id`: a replacement can itself be replaced.
    mtd resolve(id: Ref)->Ref
    {
        var result = id
        while isLocal(result) and .replace[result] != result
        {
            result = .replace[result]
        }

        if isLocal(id)
        {
            .replace[id] = result
        }

        return result
    }

    // Returns the type of a value.
    mtd const typeOf(id: Ref)->TypeId
    {
        if isConstant(id)
        {
            return .constants.get(id).type
        }

        if isGlobal(id)
        {
            return .module.globals[refIndex(id)].pointerType
        }

        let flags = .flags[id]
        if flags & .Parameter
        {
            return .info[id]
        }

        return flags & .Variable ? .variables[.info[id]].pointerType : .definition(id)[1]
    }
}

// The sizes of what inlining appends to a function, to undo it.
private struct FunctionSizes
{
    variables:   u64
    decorations: u64
    names:       u64
    idCount:     u32
}

private impl FunctionSizes
{
    func of(code: *const FunctionIr)->FunctionSizes
    {
        return {
            variables: code.variables.words.count,
            decorations: code.decorations.count,
            names: code.names.count,
            idCount: code.idCount}
    }

    mtd const restore(code: *FunctionIr)
    {
        code.variables.words.resize(.variables)
        code.decorations.resize(.decorations)
        code.names.resize(.names)
        code.idCount = .idCount
    }
}

// Writes `first`, `first + 1` and so on to `count` words.
private func fillIndices(words: [*] u32, first, count: u32)
{
    using Math
    let step  = Simd.splat(4_u32)
    var lanes = Simd.splat(first) + cast(Simd.U32x4, [0_u32, 1, 2, 3])
    var at    = 0_u32
    while count - at >= 4
    {
        Simd.store(words + at, lanes)
        lanes += step
        at    += 4
    }

    while at < count
    {
        words[at] = first + at
        at        += 1
    }
}
