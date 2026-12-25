#global private

using Sema.FilePrivate

const FilePrivateLabel = "file"

// The file's own declaration wins over a private homonym that a 'using' elsewhere brings in.
#test
{
    Swag.require(FilePrivateLabel == "file")
    Swag.require(FilePrivate.FilePrivateShared == 2)
    Swag.require(FilePrivateShared == 2)
}

#test
{
    discard FilePrivate.FilePrivateHidden     // swc-expected-error {{sema_err_symbol_private}}
}

#test
{
    discard FilePrivateHidden     // swc-expected-error {{sema_err_symbol_private}}
}
