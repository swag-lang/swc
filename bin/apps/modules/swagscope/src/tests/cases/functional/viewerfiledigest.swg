#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Gui, Gui.Testing

// The open file offers a digest in the information sheet and copies the unbroken value.
#test
{
    const Expected = "BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD"
    let path = tempFilePath("scope-digest-", ".txt")
    defer discard catch File.delete(path)
    discard expect File.writeAllText(path, "abc")

    var host: HeadlessHost
    let window = framedViewerWindow(ref host, path, false)
    for id in [ViewerCommands.ComputeSha256, ViewerCommands.CancelSha256, ViewerCommands.CopySha256, ViewerCommands.CopyFileFacts]
    {
        let state = window.sendComputeCommandStateEvent(id)
        Swag.require(state.updatedFields.has(.Icon) and state.icon.isValid(), id)
    }

    Swag.require(not window.sendComputeCommandStateEvent(ViewerCommands.ComputeSha256).hidden)
    Swag.require(window.sendComputeCommandStateEvent(ViewerCommands.CopySha256).hidden)
    window.sendCommandEvent(ViewerCommands.ComputeSha256)
    for 32 where window.information.digest.load.started
    {
        Swag.drainWork()
        host.pump()
    }

    host.pump()
    Swag.require(window.infoSheet.isLocallyVisible())
    Swag.require(Utf8.contains(window.infoSheet.text(), Expected[until 32]))
    Swag.require(window.information.digest.value.text == Expected)
    Swag.require(not window.sendComputeCommandStateEvent(ViewerCommands.CopySha256).hidden)
    window.sendCommandEvent(ViewerCommands.CopySha256)
    Swag.require(Clipboard.getString() == Expected)

    window.closeFile()
    Swag.require(window.sendComputeCommandStateEvent(ViewerCommands.CopySha256).hidden)
}

// Stopping between chunks or replacing the path during the read cannot publish a digest.
#test
{
    let path        = tempFilePath("scope-digest-source-", ".bin")
    let replacement = tempFilePath("scope-digest-replacement-", ".bin")
    defer discard catch File.delete(path)
    defer discard catch File.delete(replacement)
    var bytes: Array!{u8}
    bytes.resize(2 * ViewerFileDigest.ChunkSize)
    discard expect File.writeAllBytes(path, bytes.toSlice())
    discard expect File.writeAllBytes(replacement, bytes.toSlice())
    let version = expect File.version(path)

    var stoppedAt: u64
    let cancelled = expect ViewerFileDigest.read(path, version, func|ref stoppedAt|(offset)->bool
    {
        stoppedAt = offset
        return offset == 0
    })
    Swag.require(stoppedAt == ViewerFileDigest.ChunkSize and cancelled.text.isEmpty() and not cancelled.changed)

    let target   = path.toString()
    let incoming = replacement.toString()
    let changed  = expect ViewerFileDigest.read(path, version, func|target, incoming|(offset)->bool
    {
        if offset
        {
            expect File.move(target, incoming)
        }

        return true
    })
    Swag.require(changed.changed and changed.text.isEmpty())
}

// An empty regular file still has a digest.
#test
{
    let path = tempFilePath("scope-digest-empty-", ".txt")
    defer discard catch File.delete(path)
    discard expect File.writeAllText(path, "")
    let result = expect ViewerFileDigest.read(path, expect File.version(path))
    Swag.require(result.text == "E3B0C44298FC1C149AFBF4C8996FB92427AE41E4649B934CA495991B7852B855")
}
