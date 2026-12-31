#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Linux
#global internal

using Core

func canLaunchIndexRestart()->bool => false
func canPersistFileIndex()->bool   => true

impl ViewerWorkspace
{
    mtd startIndexRestart(_: *ViewerWindow) fail
    {
        fail Errors.BadParameterError{"administrator restart is unavailable"}
    }
}

impl IndexRestart
{
    mtd poll()->IndexRestartStatus => .Failed
    mtd clear() {}
}

func runIndexRestart(_: #move ViewerPluginRegistry, _: string) fail
{
    fail Errors.BadParameterError{"administrator restart is unavailable"}
}
