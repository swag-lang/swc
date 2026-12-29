#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Windows
#global namespace Streaming

using Swag, Core

// The I/O ring of a [[Prism.Streaming.FileSource]] on Windows, not written yet: the source reads on
// its threads there. The design of its Windows 11 I/O ring is std.prism.024, stage 6.
#[Swag.NoCopy]
struct FileRing {}

impl FileRing
{
    // Fails: Windows has no ring of the file source yet.
    func create(_: FileSourceOptions)->*FileRing fail
    {
        fail Swag.SystemError{"the file source has no I/O ring on Windows yet"}
    }

    // Never called, as no ring is ever created.
    mtd post(_: [..] const (*Read), _: *CompletionQueue)
    {
        unreachable
    }

    // Never called, as no ring is ever created.
    mtd reopen(_: string)
    {
        unreachable
    }
}
