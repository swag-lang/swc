#global if #os == Swag.TargetOs.Windows
#global internal
#global namespace Cook

using Core, Swag, Win32

#[Swag.NoCopy]
struct SharedTransfer
{
    block:  maybe *SharedTransferBlock
    state:  maybe *SharedTransferState
    handle: HANDLE
    signalEvent: HANDLE
    waitEvent: HANDLE
}

impl SharedTransfer
{
    func open(id: string, create: bool, progressOnly = false)->SharedTransfer fail
    {
        let name = Utf16.toZeroTerminated(Format.toString("Local\\%", id))
        var result: #returntype
        let size = cast(u32, progressOnly ? #sizeof(SharedTransferState) : #sizeof(SharedTransferBlock))
        if create
        {
            result.handle = try CreateFileMappingW(INVALID_HANDLE_VALUE, null, PAGE_READWRITE, 0, size, name.buffer)
        }
        else
        {
            result.handle = try OpenFileMappingW(FILE_MAP_WRITE, FALSE, name.buffer)
        }
        let view = try MapViewOfFile(result.handle, FILE_MAP_WRITE, 0, 0, size)
        result.state = assume cast(*SharedTransferState, view)
        if not progressOnly
        {
            result.block = assume cast(*SharedTransferBlock, view)
            let parent = Utf16.toZeroTerminated(Format.toString("Local\\%-parent", id))
            let worker = Utf16.toZeroTerminated(Format.toString("Local\\%-worker", id))
            result.signalEvent = try CreateEventW(null, FALSE, FALSE, create ? worker.buffer : parent.buffer)
            result.waitEvent = try CreateEventW(null, FALSE, FALSE, create ? parent.buffer : worker.buffer)
        }

        return #move result
    }

    mtd signal(value: u32)
    {
        let block = unwrap .block
        block.ready.storeRelease(value)
        catch SetEvent(.signalEvent)
    }

    mtd waitForChange(observed: u32, milliseconds: u32)
    {
        let block = unwrap .block
        if block.ready.loadAcquire() == observed
        {
            discard catch WaitForSingleObject(.waitEvent, milliseconds)
        }
    }

    mtd opDrop()
    {
        if .state
        {
            catch UnmapViewOfFile(.state)
        }
        if .handle
        {
            discard CloseHandle(.handle)
        }
        if .signalEvent
        {
            discard CloseHandle(.signalEvent)
        }
        if .waitEvent
        {
            discard CloseHandle(.waitEvent)
        }
    }
}
