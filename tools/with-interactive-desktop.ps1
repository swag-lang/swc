param(
    [Parameter(Mandatory = $true)]
    [scriptblock]$Command
)

if (-not ('SwagInteractiveDesktop' -as [type])) {
    Add-Type -ErrorAction Stop -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Text;

public static class SwagInteractiveDesktop
{
    private const uint ReadDesktopObjects = 0x0001;
    private const int ObjectName = 2;
    private const uint GetScreenSaverActive = 0x0010;
    private const uint SetScreenSaverActive = 0x0011;
    private const uint KeepSystemAndDisplayAwake = 0x80000003;

    [DllImport("user32.dll", SetLastError = true)]
    private static extern IntPtr OpenInputDesktop(uint flags, bool inherit, uint access);

    [DllImport("user32.dll")]
    private static extern bool CloseDesktop(IntPtr desktop);

    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool GetUserObjectInformation(IntPtr handle, int index, StringBuilder value, int size, out int required);

    [DllImport("user32.dll", EntryPoint = "SystemParametersInfoW", SetLastError = true)]
    private static extern bool ReadSystemParameter(uint action, uint parameter, out int value, uint flags);

    [DllImport("user32.dll", EntryPoint = "SystemParametersInfoW", SetLastError = true)]
    private static extern bool WriteSystemParameter(uint action, uint parameter, IntPtr value, uint flags);

    [DllImport("kernel32.dll")]
    private static extern uint SetThreadExecutionState(uint state);

    public static string InputDesktopName()
    {
        IntPtr desktop = OpenInputDesktop(0, false, ReadDesktopObjects);
        if (desktop == IntPtr.Zero)
            throw new Win32Exception();

        try
        {
            var name = new StringBuilder(256);
            int required;
            if (!GetUserObjectInformation(desktop, ObjectName, name, name.Capacity * sizeof(char), out required))
                throw new Win32Exception();
            return name.ToString();
        }
        finally
        {
            CloseDesktop(desktop);
        }
    }

    public static bool ScreenSaverActive()
    {
        int active;
        if (!ReadSystemParameter(GetScreenSaverActive, 0, out active, 0))
            throw new Win32Exception();
        return active != 0;
    }

    public static void SetScreenSaver(bool active)
    {
        // Apply to the session without writing the user profile.
        if (!WriteSystemParameter(SetScreenSaverActive, active ? 1u : 0u, IntPtr.Zero, 0))
            throw new Win32Exception();
    }

    public static uint KeepAwake()
    {
        uint previous = SetThreadExecutionState(KeepSystemAndDisplayAwake);
        if (previous == 0)
            throw new InvalidOperationException("Windows refused the display and sleep request.");
        return previous;
    }

    public static void RestoreExecutionState(uint previous)
    {
        if (SetThreadExecutionState(previous) == 0)
            throw new InvalidOperationException("Windows refused to restore the previous execution state.");
    }
}
'@
}

$desktop = [SwagInteractiveDesktop]::InputDesktopName()
if ($desktop -ne 'Default') {
    throw "An unlocked Windows desktop is required. The input desktop is '$desktop'."
}

$screenSaverWasActive = [SwagInteractiveDesktop]::ScreenSaverActive()
$previousExecutionState = [SwagInteractiveDesktop]::KeepAwake()
try {
    if ($screenSaverWasActive) {
        [SwagInteractiveDesktop]::SetScreenSaver($false)
        if ([SwagInteractiveDesktop]::ScreenSaverActive()) {
            throw 'The Windows screen saver is still enabled.'
        }
    }

    $global:LASTEXITCODE = 0
    & $Command
    $commandExit = $LASTEXITCODE
}
finally {
    try {
        if ($screenSaverWasActive) {
            [SwagInteractiveDesktop]::SetScreenSaver($true)
        }
    }
    finally {
        [SwagInteractiveDesktop]::RestoreExecutionState($previousExecutionState)
    }
}

exit $commandExit
