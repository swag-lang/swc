#global internal
#global namespace Vulkan.Shader.Glsl

using Core, Math

// Everything one compilation uses. Its storage serves one shader after another.
#[Swag.NoCopy]
struct Context
{
    stream:     TokenStream
    globals:    Scope
    module:     ShaderModule
    unit:       Unit
    body:       Body           // Compiles the declarations, and the functions of a small shader.
    initial:    FunctionIr     // Code of the constant expressions at global scope.
    workers:    Array!{*Worker}
    renamed:    Array!{Ref}
    finisher:   InterfacePass
    optimizer:  Optimizer
    debugLines: DebugLines
    writer:     Writer
}

// What a thread compiles functions with, apart from the others: the types and the constants it
// adds are its own until they are merged.
#[Swag.NoCopy]
private struct Worker
{
    types:     TypeTable
    constants: ConstantTable
    body:      Body
    merge:     OverlayMerge
    owned:     Array!{u32}     // The functions it compiled.
}

// Tokens of function bodies from which several threads compile them.
//
// The size of a shader decides alone, so the words do not depend on the machine.
private const ParallelTokens = 12_000

// Compiles `source` to SPIR-V, in place of the contents of `words`.
//
// Safe to call from several threads. The words depend on `source` alone.
func compileShader(source: *const Source, words: *Array!{u32}) fail
{
    let context = g_Pool.take()
    defer g_Pool.giveBack(context)
    try context.compile(source, words)
}

impl Context
{
    mtd opDrop()
    {
        for worker in .workers
        {
            Memory.delete!{Worker}(worker)
        }
    }

    mtd compile(source: *const Source, words: *Array!{u32}) fail
    {
        try preprocess(source, ref .stream)
        .module.reset(source.stage)
        .globals.reset(.stream.names.entries.count)
        .initial.reset()
        .unit = {source, ref .stream, ref .globals, ref .module}
        .body.bind(ref .unit, ref .module.types, ref .module.constants, ref .initial)
        try declareBuiltinVariables(ref .unit)
        DebugLines.open(ref .unit)

        catch .compileText() as error
        {
            try .failFirst()
            fail error
        }

        try .checkCalls()

        .module.markReachable()
        .module.roundConstants(ref .renamed)
        .finisher.run(ref .unit)
        .optimizer.run(ref .module, source.compileOptions.optimization)
        if .module.hasLines
        {
            .debugLines.run(ref .module)
        }

        try .writer.write(ref .unit, words)
    }

    private mtd compileText() fail
    {
        try .body.parseDeclarations()
        try .compileFunctions()
    }

    // Compiles the bodies.
    private mtd compileFunctions() fail
    {
        var tokenCount = 0_u32
        for function in .globals.functions where function.bodyBegin != 0
        {
            tokenCount += function.bodyEnd - function.bodyBegin
        }

        if tokenCount >= ParallelTokens
        {
            try .compileInParallel()
            return
        }

        for index in cast(u32, .globals.functions.count) where .globals.functions[index].bodyBegin != 0
        {
            try .compileFunction(index)
        }
    }

    private mtd compileFunction(index: u32) fail
    {
        .body.bind(ref .unit, ref .module.types, ref .module.constants, ref .module.functions[index])
        try .body.compileFunction(index)
    }

    private mtd compileInParallel() fail
    {
        const MaxWorkers = 16_u64
        let count = Math.min(MaxWorkers, cast(u64, Swag.workerCount()) + 1, .globals.functions.count)
        while .workers.count < count
        {
            .workers.add(Memory.new!{Worker}())
        }

        // Each task takes functions until none is left, so a large one delays nothing. All of them
        // are compiled even when the calling work is asked to stop: other works can wait for the
        // same words.
        var next    = 0_u32
        var failed: Swag.AtomicFlag
        let workers = .workers.toSlice()[0 until count]
        let unit    = ref .unit
        var tasks:  Swag.TaskGroup
        for place in 1 until count
        {
            tasks.spawn(func|workers, unit, ref next, ref failed, place|() fail { try workers[place].run(unit, ref next, ref failed); })
        }

        try workers[0].run(unit, ref next, ref failed)
        try tasks.join()

        // The functions merge in their order, whichever worker has them.
        for worker, place in workers
        {
            worker.merge.bind(ref .module, ref worker.types, ref worker.constants)
            for function in worker.owned
            {
                .module.functions[function].worker = cast(u32, place)
            }
        }

        for index in cast(u32, .globals.functions.count) where .globals.functions[index].bodyBegin != 0
        {
            let function = ref .module.functions[index]
            .workers[function.worker].merge.merge(function)
        }
    }

    // Fails with the error of the first body of the text that has one.
    //
    // Declarations, bodies and threads each find an error of their own. This gives the one that a
    // compiler that reads the text once would find, at the cost of compiling the bodies again.
    private mtd failFirst() fail
    {
        let functions = ref .globals.functions
        var previous  = 0_u32
        while true
        {
            var first = Unassigned
            for index in cast(u32, functions.count) where functions[index].bodyBegin > previous
            {
                if first == Unassigned or functions[index].bodyBegin < functions[first].bodyBegin
                {
                    first = index
                }
            }

            if first == Unassigned
            {
                break
            }

            previous = functions[first].bodyBegin
            .module.functions[first].clearCode()
            try .compileFunction(first)
        }
    }

    // Refuses calls to functions without a body, and recursion.
    private mtd checkCalls() fail
    {
        enum Visit: u8
        {
            New
            Open     // Its callees are being visited.
            Done
        }

        // The later stages visit the calls again, so the limit covers their recursion too.
        const MaxNesting = 512_u32

        // Gives in `heights` how many calls are one in the other from `function`.
        func visit(context: *Context, visits: *Array!{Visit}, heights: *Array!{u32}, function: u32, depth: u32) fail
        {
            deref ref visits[function] = .Open
            for callee in context.module.functions[function].calls
            {
                let symbol = context.globals.functions[callee]
                let name   = context.stream.names.text(symbol.name)
                if not symbol.bodyBegin
                {
                    let line = context.stream.tokens[symbol.order].line
                    fail shaderError(context.unit.source, line, Format.toString("no function definition (body) found: %", name))
                }

                if visits[callee] == .Open
                {
                    let line = context.stream.tokens[symbol.bodyBegin].line
                    fail shaderError(context.unit.source, line, Format.toString("recursion detected: %", name))
                }

                if visits[callee] == .New
                {
                    try visit(context, visits, heights, callee, depth + 1)
                }

                heights[function] = Math.max(heights[function], heights[callee] + 1)
                if depth == MaxNesting or heights[function] > MaxNesting
                {
                    let line = context.stream.tokens[symbol.order].line
                    fail shaderError(context.unit.source, line, Format.toString("calls nested too deeply: %", name))
                }
            }

            visits[function] = .Done
        }

        var visits: Array!{Visit}
        visits.resize(.module.functionCount)
        var heights: Array!{u32}
        heights.resize(.module.functionCount)
        for index in .module.functionCount where visits[index] == .New
        {
            try visit(me, ref visits, ref heights, index, 0)
        }
    }
}

private impl Worker
{
    // Compiles functions of `unit` that no other worker took yet, until one of them raises `failed`.
    mtd run(unit: *Unit, next: *u32, failed: *Swag.AtomicFlag) fail
    {
        .types.resetOverlay(ref unit.module.types)
        .constants.resetOverlay(ref unit.module.constants)
        .owned.clear()
        defer #fail failed.raise()
        let functions = ref unit.globals.functions
        while not failed.isRaised()
        {
            let index = Atomic.add(next, 1)
            if index >= functions.count
            {
                break
            }

            if functions[index].bodyBegin
            {
                .owned.add(index)
                .body.bind(unit, ref .types, ref .constants, ref unit.module.functions[index])
                try .body.compileFunction(index)
            }
        }
    }
}

// The contexts that no compilation uses.
//
// A context keeps the storage of the largest shader it compiled, so the pool keeps few of them.
#[Swag.NoCopy]
private struct ContextPool
{
    lock: Swag.Mutex
    idle: Array!{*Context}
}

private impl ContextPool
{
    mtd take()->*Context
    {
        scope
        {
            .lock.lock()
            defer .lock.unlock()
            if .idle.count
            {
                return .idle.popBack()
            }
        }

        return Memory.new!{Context}()
    }

    mtd giveBack(context: *Context)
    {
        scope
        {
            .lock.lock()
            defer .lock.unlock()
            if .idle.count < Hardware.processorCount()
            {
                .idle.add(context)
                return
            }
        }

        Memory.delete!{Context}(context)
    }
}

private var g_Pool: ContextPool

#drop
{
    for context in g_Pool.idle
    {
        Memory.delete!{Context}(context)
    }

    g_Pool.idle.clear()
}
