#global #[Swag.StrictSafety]

#global private

using Core, Gui

// The first-launch driver choice is offered only for a container that authenticates without access.
#test
{
    var window: MainWindow
    window.operation.kind = .CheckEmptyAccess
    for password in ["", "password"]
    {
        let path = Testing.tempFilePath("vault launch access-", ".container-data")
        defer discard catch File.delete(path)
        var volume = expect Volume.create(path, password, MinimumSize)
        volume.close()

        window.operation.path = path
        window.runOperation()
        if password.count == 0
        {
            Swag.require(window.operation.error.isEmpty())
        }
        else
        {
            let outcome = window.operation.error.value()
            if outcome is Error as error
            {
                Swag.require(error.kind == .PasswordOrDamaged)
            }
            else
            {
                Swag.require(false, "protected launch should refuse empty access")
            }
        }
    }
}
