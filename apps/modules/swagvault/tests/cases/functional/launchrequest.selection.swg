#global #[Swag.StrictSafety]
#global private

using Core, Gui

#test
{
    let path = Testing.tempFilePath("vault launch é-", ".container-data")
    defer discard catch File.delete(path)
    discard expect File.writeAllText(path, "container")
    let executable = Env.executablePath()
    let directory  = unwrap Path.directoryName(path)
    let arguments  = [executable, "--hide", "swag.sandbox", "swag.smoke=40", directory, path.toString()]
    let selected   = vaultLaunchFile(arguments)
    Swag.require(Path.equals(selected, path))
    Swag.require(vaultLaunchFile([executable]).isEmpty())
    Swag.require(vaultLaunchFile([executable, "--hide", "swag.smoke=40"]).isEmpty())
}
