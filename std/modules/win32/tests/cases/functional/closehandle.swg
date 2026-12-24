#global if #os == Swag.TargetOs.Windows
#global private

using Swag

#test
{
    let handle = expect CreateEventW(null, FALSE, FALSE, null)
    Swag.require(CloseHandle(handle) != FALSE)
}
