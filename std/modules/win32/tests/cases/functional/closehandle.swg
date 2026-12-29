#global if #os == Swag.TargetOs.Windows
#global private
#global #[Swag.StrictSafety]

using Swag

#[Swag.Trusted("The event has no name and no attributes, and its handle is closed once")]
#test
{
    let handle = expect CreateEventW(null, FALSE, FALSE, null)
    Swag.require(CloseHandle(handle) != FALSE)
}
