#global #[Swag.StrictSafety]
#global public

using Core

// Where [[Gpu.ShaderCache.find]] or [[Gpu.ShaderCache.load]] got a shader.
enum ShaderOrigin
{
    Missing     // No tier holds it and it was not cooked.
    Found       // A tier held it.
    Cooked      // It was compiled by this call.
}

// The SPIR-V of a shader and where it came from.
struct CookedShader
{
    public
    {
        origin: ShaderOrigin
        words:  Array!{u32}     // The SPIR-V words; empty when missing.
        error:  String          // Why it is missing or could not be cooked.
    }
}

// A device obtains text-based stages from an optional store. The device owns the supplied store
// and releases it after its shader and pipeline workers have stopped.
public interface IShaderStore
{
    mtd findStage(source: ShaderTextSource)->CookedShader
    mtd cookStage(source: ShaderTextSource)->CookedShader
    mtd compileStage(source: ShaderTextSource)->Array!{u32} fail
    mtd const specializeCompute(text: string, storageBytes: u64, reloaded: bool)->String
    mtd const canCookStage()->bool
    mtd counts()->struct {compiled: u64, found: u64, compiling: u32}
    mtd release()
}

// Gives the reason a text stage cannot be used when the device has no store.
internal func missingShaderStore()->CookedShader => {error: "the stage needs a shader store or precompiled code"}
