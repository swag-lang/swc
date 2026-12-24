#global internal
#global namespace Vulkan.Shader.Glsl

using Core

// Places the `OpLine` of the debug information.
//
// The bodies mark where a line starts. Such a mark holds until the end of its block only, and many
// change nothing: this keeps one where the line changes, and repeats it in each block.
struct DebugLines
{
    code: WordBuffer
}

impl DebugLines
{
    // Finds the files that `#line` names, before the bodies compile.
    func open(unit: *Unit)
        where ends any ShaderModule.files
        where ends any ShaderModule.globals
    {
        let module = unit.module
        module.hasLines = unit.source.compileOptions.debugInfo and unit.source.compileOptions.optimization == .None
        if not module.hasLines
        {
            return
        }

        for change in unit.stream.files
        {
            // The files of the globals follow each other.
            var id = module.sourceFile
            if change.name
            {
                id = NoRef
                for known in module.files
                {
                    if module.globalAt(known.id).name == change.name
                    {
                        id = known.id
                    }
                }

                if id == NoRef
                {
                    id = module.addGlobal({kind: .SourceFile, name: change.name})
                }
            }

            module.files.add({at: change.at, id: id})
        }
    }

    mtd run(module: *ShaderModule)
        where ends .code.words
    {
        for index in module.functionCount where module.functions[index].reachable
        {
            .place(ref module.functions[index])
        }
    }

    private mtd place(function: *FunctionIr)
    {
        const LineWords = 4_u64
        let words = function.code.words.toSlice()
        var file, line, writtenFile, writtenLine: u32
        var at    = 0_u64
        .code.words.clear()
        while at < words.count
        {
            let instruction = Swag.makeSlice(words.buffer + at, cast(u64, words[at] >> 16))
            at += instruction.count
            switch cast(SpvOp, instruction[0] & 0xFFFF)
            {
            case .Line:
                Swag.assert(instruction.count == LineWords)
                file = instruction[1]
                line = instruction[2]
                continue

            case .Label:
                writtenFile = 0
                writtenLine = 0

            case .Phi:
                break     // Nothing comes between the phis of a block.

            default:
                if file and (file != writtenFile or line != writtenLine)
                {
                    .code.add(.Line, file, line, 0)
                    writtenFile = file
                    writtenLine = line
                }
            }

            .code.words.add(instruction)
        }

        function.code.words.clear()
        function.code.words.add(.code.words.toSlice())
    }
}

impl Body
{
    // Marks that the instructions to come are of the current token, for the debug information.
    #[Swag.Inline]
    mtd markLine()
        where ends any FunctionIr.code.words
    {
        if .unit.module.hasLines
        {
            .code.code.add(.Line, .unit.module.fileAt(.at), .line(), 0)
        }
    }
}
