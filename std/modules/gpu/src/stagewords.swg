#global #[Swag.StrictSafety]
#global internal

using Core

// The SPIR-V of a stage: words that a pipeline owns, or those of a function that the program holds.
struct StageWords
{
    owned: Array!{u32}
    #[Swag.View]
    code:  maybe *const Swag.ShaderCode     // Holds the words when it is there.
}

impl StageWords
{
    mtd const toSlice()->[..] const u32
        where result from me
    {
        if let code = .code
        {
            return code.words
        }

        return .owned.toSlice()
    }

    mtd const isEmpty()->bool => .toSlice().count == 0

    mtd const hash(seed = 0_u64)->u64 => Hash.xxHash64(Slice.asBytes(.toSlice()), seed)
}

// A stage kept once the description that gave it is gone: a copy of its text, or the function that the program holds.
struct KeptStage
{
    text: String
    #[Swag.View]
    code: maybe *const Swag.ShaderCode
}

impl KeptStage
{
    func of(stage: StageSource)->KeptStage => {text: stage.wholeText(), code: stage.code}

    mtd const isEmpty()->bool => .code == null and .text.isEmpty()

    // Returns the stage, whose text lasts as long as `me`.
    mtd const source()->StageSource
        where result from me
    {
        return {text: .text, code: .code}
    }

    mtd clear()
    {
        .text.clear()
        .code = null
    }
}

// Returns a stage whose text is in one piece. `storage` holds this text when the stage refers to files.
func wholeStage(stage: StageSource, storage: *String)->StageSource
    where result from stage or storage
    where ends storage.buffer
{
    if stage.files.count == 0
    {
        return stage
    }

    deref storage = stage.wholeText()
    return {text: storage.toString(), code: stage.code}
}

// Returns a stage that a pipeline needs.
func requiredStage(stage: StageSource)->StageSource fail
    where result from stage
{
    if stage.isEmpty()
    {
        fail Errors.BadParameterError{"the pipeline has no shader for one of its stages"}
    }

    return stage
}
