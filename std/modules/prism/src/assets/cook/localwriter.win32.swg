#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Windows
#global internal
#global namespace Cook

using Swag, Core, Win32

// The sidecar stays in place. Exclusive sharing lasts as long as this handle is open.
func tryLockLocalWriter(path: string)->File.FileStream fail
{
    return catch File.open(path, .OpenOrCreate, .ReadWrite, .Zero) as error
    {
        if error is Swag.SystemError as native where native.errorID == ERROR_SHARING_VIOLATION
        {
            return {}
        }

        fail error
    }
}

func tryLockLocalReader(path: string)->File.FileStream fail
{
    if not File.exists(path)
    {
        var created = catch File.open(path, .OpenOrCreate, .ReadWrite, .ReadWrite) orelse File.FileStream{}
        created.close()
    }

    return catch File.open(path, .Open, .Read, .Read) as error
    {
        if error is Swag.SystemError as native where native.errorID == ERROR_SHARING_VIOLATION
        {
            return {}
        }

        fail error
    }
}
