#global public

using Core

// Reports a GUI startup error to standard error.
//
// Windows also displays a system message box when `nativeDialog` is enabled. Call this at the
// application entry point after a startup failure. Automated callers can disable the message box.
func reportStartupError(title: string, error: maybe any, nativeDialog = true)
{
    let caption = title.count ? title : "Application"
    let message = Format.toString("% could not start. %", caption, Errors.message(error))
    let line    = Format.toString("%\n", message)
    #static if #os == Swag.TargetOs.Windows
    {
        writeStartupError(line.toString())
        if nativeDialog
        {
            let utfTitle   = Utf16.toZeroTerminated(caption)
            let utfMessage = Utf16.toZeroTerminated(message.toString())
            discard Win32.MessageBoxW(null, utfMessage.buffer, utfTitle.buffer, Win32.MB_OK | Win32.MB_ICONERROR)
        }
    }
    else
    {
        discard nativeDialog
        Debugger.log(line.toString())
    }
}

#static if #os == Swag.TargetOs.Windows
{
    private func writeStartupError(line: string)
    {
        let handle = Win32.GetStdHandle(Win32.STD_ERROR_HANDLE)
        if not handle or handle == Win32.INVALID_HANDLE_VALUE
        {
            return
        }

        var offset = 0_u64
        while offset < line.count
        {
            let count     = cast(u32, Swag.min(line.count - offset, cast(u64, Swag.U32.Max)))
            let bytes     = line[offset until offset + count]
            var written: u32
            let succeeded = catch Win32.WriteFile(handle, bytes.buffer, count, ref written, null) orelse 0
            if not succeeded or not written
            {
                return
            }

            offset += written
        }
    }
}

internal impl Application
{
    mtd createStartupSurface(x, y, width, height: s32, title: maybe string, flags = SurfaceFlags.StandardWindow, view: maybe *Wnd = null, hook: maybe HookEvent = null, vulkan = false)->*Surface
    {
        if not vulkan
        {
            return expect .createSurface(x, y, width, height, flags, view, hook)
        }

        var surface: maybe *Surface
        catch
        {
            try .useVulkan()
            surface = try .createSurface(x, y, width, height, flags, view, hook)
        }
            as error
        {
            reportStartupError(title orelse "Application", error, nativeDialog: Env.smokeFrames() == 0)
            Env.exit(1)
        }

        return unwrap surface
    }
}
