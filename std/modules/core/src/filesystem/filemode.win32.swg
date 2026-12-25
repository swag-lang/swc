#global if #os == Swag.TargetOs.Windows
#global namespace File

using Core.Errors

public func makeExecutable(fullName: string) fail
{
    if not exists(fullName)
    {
        fail FileNotFoundError{"file does not exist", fileName: mkString(fullName)}
    }
}
