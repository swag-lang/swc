#global #[Swag.StrictSafety]
#global private

using Core

#test
{
    var work = DriverWorkspace{root: rootOfSources()}
    work.add("app/module.swg", "#import(\"core\", location: \"swag@std\")\n")
    work.add("app/src/main.swg", """
        using Core

        func runesAsBytes(index: Utf8.RuneIndex)->Utf8.ByteOffset => index
        func bytesAsRunes(offset: Utf8.ByteOffset)
        {
            discard Utf8.byteIndex("é", offset)
        }

        #main
        {
            discard runesAsBytes(cast(Utf8.RuneIndex, 0))
            bytesAsRunes(cast(Utf8.ByteOffset, 0))
        }
        """)
    let errors = work.run("sema --module app -bc release")
    Swag.require(errors.contains("error[sema_err_cannot_cast]: return value has type 'RuneIndex', but function 'runesAsBytes' returns 'ByteOffset'"), errors)
    Swag.require(errors.contains("error[sema_err_cannot_cast]: argument 2 for call to 'byteIndex' has type 'ByteOffset', but parameter 'runeIndex' needs 'RuneIndex'"), errors)
}
