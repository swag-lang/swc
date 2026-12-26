#global if #os == Swag.TargetOs.Windows
#global namespace File
#global #[Swag.StrictSafety]

using Core.Errors

public func makeExecutable(fullName: string) fail
{
    if not exists(fullName)
    {
        fail FileNotFoundError{"file does not exist", fileName: mkString(fullName)}
    }
}

// A new Windows file receives the access list of its directory, which the replaced one had too.
internal func keepPermissions(target, staged: string) fail
{
    discard target
    discard staged
}
