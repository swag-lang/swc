#global if #os == Swag.TargetOs.Linux
#global #[Swag.StrictSafety]

const SupportsWinFspInstall = false

func hasInstalledWinFsp()->bool => false

func installWinFspNative() fail { fail volumeError(.DriverUnavailable) }
