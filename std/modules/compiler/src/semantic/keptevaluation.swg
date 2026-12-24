#global internal
#global namespace Semantic

using Core

// Follows one evaluation that can have its result in the cache of the program.
struct KeptEvaluation
{
    log:    ResultLog     // Receives what the result adds to the data
    steps:  s64           // Instructions of the evaluation after the ones that showed that it is long
    isOpen: bool          // The result is asked for, and can be kept

    private
    {
        body:       *const Body
        type:       TypeId
        walk:       EvaluationWalk
        context:    Array!{u64}       // Words for what decides the result besides the program
        outline:    EvaluationKey     // Names the list of the functions that ran as machine code
        isCompiled: bool
        key:        EvaluationKey
        state:      ProgramState
    }
}

// Tells whether something changed the data of the program.
private struct ProgramState
{
    bytes, addresses: u64
    changes: u32
}

impl KeptEvaluation
{
    // Follows the evaluation that the first function of an image does for `body`, whose result has the type `type`.
    func of(body: *const Body, image: *const Image, type: TypeId)->KeptEvaluation
    {
        return {body: body, type: type, walk: {body.program, image}}
    }

    // Prepares to look for the result. `words` tell what changes it besides the code and the data.
    mtd open(words: [..] const u64)
    {
        let program = .body.program
        .isOpen = program.evaluations.isOpen() and program.runs.isEmpty()
        if not .isOpen
        {
            return
        }

        .context.clear()
        .context.add(words)
    }

    // Looks for a result that the interpreter found with at most `limit` instructions. What any function of the image
    // does can change it.
    mtd find(limit: s64)->bool
    {
        if not .isOpen
        {
            return false
        }

        .walk.run(.body, .Whole)
        .key = .keyOf()
        return .read(limit)
    }

    // Looks for a result that machine code found. Only what the functions that ran do can change it.
    mtd findCompiled()->bool
    {
        if not .isOpen
        {
            return false
        }

        .walk.run(.body, .Outline)
        .walk.addText(.body.program.units[.body.unit].source.path)
        .outline = .keyOf()
        let functions = .body.program.evaluations.readFunctions(.outline)
        if functions.isEmpty()
        {
            return false
        }

        .walk.run(.body, .Chosen, functions.toSlice())
        .key = .keyOf()
        return .read(0)
    }

    // Tells which functions of the image ran as machine code.
    mtd setFunctions(ran: [..] const bool)
    {
        .walk.run(.body, .Ran, ran)
        .key        = .keyOf()
        .isCompiled = true
    }

    // Adds the result that was found to the program, and returns its place.
    mtd addResult()->u64
    {
        .body.program.evaluations.reused += 1
        return .log.placeOfResult()
    }

    // Starts to follow what the result adds to the program, which begins with `size` bytes at `offset`.
    mtd start(offset, size, align: u64)
    {
        .log = {}
        .log.addData(offset, size, align, false)
    }

    // Notes that the whole result was read. What comes next must change nothing.
    mtd close()
    {
        .isOpen = .isOpen and .log.close(ref .walk)
        .state  = .programState()
    }

    // Keeps the result, unless the evaluation changed the program. `isSure` tells that only its code and the data that
    // it reads decide it.
    mtd save(isSure: bool)
    {
        let cache = ref .body.program.evaluations
        if .isOpen and .state == .programState()
        {
            if .isCompiled
            {
                cache.writeFunctions(.outline, ref .walk.expanded)
            }

            cache.writeResult(.key, ref .log, .steps, isSure)
        }
    }
}

private impl KeptEvaluation
{
    // Returns the key of the walk, which then also holds what does not come from the image.
    mtd keyOf()->EvaluationKey
    {
        .walk.words.add(.context.toSlice())
        .walk.addText(.body.program.evaluations.compiler)
        .walk.addType(.type)
        return .walk.key()
    }

    mtd read(limit: s64)->bool
    {
        .log = {}
        return .body.program.evaluations.readResult(.key, ref .log, ref .steps) and
               .steps <= limit and
               .log.addTo(ref .walk)
    }

    mtd const programState()->ProgramState
    {
        let program = .body.program
        return {program.module.data.count, program.module.relocations.count, program.changeCount}
    }
}
