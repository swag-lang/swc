#global if #command == Swag.CompilerCommand.Test

using Swag, Core

// PNG chunk lengths above the format limit fail before the writer reserves a payload.
#test
{
    var failed = false
    catch Png.validateChunkLength(0x80000000_u64) as e
    {
        failed = true
        Swag.require(Errors.message(e) == "PNG chunk exceeds the maximum supported size")
    }

    Swag.require(failed)
}
