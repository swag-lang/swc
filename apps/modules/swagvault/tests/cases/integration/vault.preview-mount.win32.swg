#global #[Swag.StrictSafety]
#global if Core.WINDOWS and #hastag("vault.integration")

using Core

namespace Integration
{
    const PreviewContainerSize = 512_u64 * 1024 * 1024

    #[Swag.Propagate]
    func runPreviewMount() fail
    {
        let args = Env.arguments()
        var box  = Sandbox.create()
        defer box.cleanup()

        var created = Volume.create(box.container, "", PreviewContainerSize)
        created.close()
        box.mountVolume("")
        File.writeAllText(args[2], Format.toString("%\n%\n%\n", box.mountPoint, box.root, box.container))
        Console.println("Preview test drive mounted at ", box.mountPoint)

        // The external stop file releases the test drive when its owner is done inspecting it.
        let stopPath = Path.combine(box.root, "stop")
        while not File.exists(stopPath)
        {
            Threading.Thread.sleep(250_ms)
        }

        box.closeSandbox()
    }

    func runPreviewMountAndExit()
    {
        discard catch runPreviewMount() as e
        {
            Console.println("FAIL: ", errorMessage(e))
            Env.exit(1)
        }

        Env.exit(0)
    }
}
