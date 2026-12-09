#global if #command == Swag.CompilerCommand.Test

using Swag, Core

// The importer regenerates the type information. Core's field attribute retains its identity.
#test
{
    let structure = assume cast(*const Swag.TypeInfoStruct, #typeof(Scc.ChunkInfo))
    for field in structure.fields where field.name() == "tagBinUnknownFields"
    {
        Swag.require(Reflection.hasAttribute(field, Serialization.NoSerialize))
        return
    }

    Swag.require(false, "the Core field must appear in imported type information")
}
