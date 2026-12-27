#global if #os == Swag.TargetOs.Windows
#global internal
#global namespace Cook

using Core, Swag, Win32

#[Swag.NoCopy]
struct SharedTransfer
{
    block:  maybe *SharedTransferBlock
    handle: HANDLE
}

impl SharedTransfer
{
    func open(id: string, create: bool)->SharedTransfer fail
    {
        let name = Utf16.toZeroTerminated(Format.toString("Local\\%", id))
        var result: #returntype
        if create
        {
            result.handle = try CreateFileMappingW(INVALID_HANDLE_VALUE, null, PAGE_READWRITE, 0, #sizeof(SharedTransferBlock), name.buffer)
        }
        else
        {
            result.handle = try OpenFileMappingW(FILE_MAP_WRITE, FALSE, name.buffer)
        }
        result.block = assume cast(*SharedTransferBlock, try MapViewOfFile(result.handle, FILE_MAP_WRITE, 0, 0, #sizeof(SharedTransferBlock)))
        return #move result
    }

    mtd opDrop()
    {
        if .block
        {
            catch UnmapViewOfFile(.block)
        }
        if .handle
        {
            discard CloseHandle(.handle)
        }
    }
}
