using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

internal static class ThreadDescriptions
{
    private const uint QueryLimitedInformation = 0x0800;

    [DllImport("kernel32")]
    private static extern SafeWaitHandle OpenThread(uint access, bool inheritHandle, uint id);

    [DllImport("kernel32")]
    private static extern uint GetProcessIdOfThread(SafeWaitHandle thread);

    [DllImport("kernelbase")]
    private static extern int GetThreadDescription(SafeWaitHandle thread, out nint description);

    [DllImport("kernel32")]
    private static extern nint LocalFree(nint memory);

    public static void Read(int pid, Dictionary<int, string> names)
    {
        if (pid <= 0)
            return;

        try
        {
            using var process = Process.GetProcessById(pid);
            foreach (ProcessThread thread in process.Threads)
            {
                using var handle = OpenThread(QueryLimitedInformation, false, (uint)thread.Id);
                if (handle.IsInvalid || GetProcessIdOfThread(handle) != pid ||
                    GetThreadDescription(handle, out var description) < 0 || description == 0)
                    continue;

                try
                {
                    if (Marshal.PtrToStringUni(description) is { Length: > 0 } name)
                        names[thread.Id] = name;
                }
                finally
                {
                    LocalFree(description);
                }
            }
        }
        catch (Exception error) when (error is ArgumentException or InvalidOperationException
                                      or Win32Exception or EntryPointNotFoundException)
        {
            // Thread descriptions are optional, including when the process has already exited.
        }
    }
}
