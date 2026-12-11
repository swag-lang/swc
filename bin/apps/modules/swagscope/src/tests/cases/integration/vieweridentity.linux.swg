#global if #command == Swag.CompilerCommand.Test
#global if #os == Swag.TargetOs.Linux
#global private

using Core, Gui

// Older link records described the link entry and cannot be upgraded to a target identity.
#[Swag.TestTag("integration.filesystem")]
#test
{
    let target = Testing.tempFilePath("scope-identity-target-", ".txt")
    let link   = Testing.tempFilePath("scope-identity-link-", ".txt")
    defer discard catch File.delete(target)
    defer discard catch File.delete(link)
    discard expect File.writeAllText(target, "source")
    let linked = Linux.symlinkat(target.storage(), Linux.AT_FDCWD, link.storage())
    Swag.require(linked == 0)

    let identity = viewerFileIdentity(link)
    Swag.require(not identity.isEmpty() and identity == viewerFileIdentity(target))
    Swag.require(legacyViewerFileIdentity(link).isEmpty())
}

// The open-document sheet must not attach a link's time to its target's size.
#[Swag.TestTag("integration.filesystem")]
#test
{
    let target = Testing.tempFilePath("scope-info-target-", ".txt")
    let link   = Testing.tempFilePath("scope-info-link-", ".txt")
    defer discard catch File.delete(target)
    defer discard catch File.delete(link)
    const Sample = "Scope reports facts about the opened file."
    discard expect File.writeAllText(target, Sample)
    Swag.require(Linux.symlinkat(target.storage(), Linux.AT_FDCWD, link.storage()) == 0)
    Swag.require((expect File.info(link)).attributes.has(.ReparsePoint))

    var host: Testing.HeadlessHost
    let window = framedViewerWindow(ref host, link, false)
    window.toggleInformation()
    let info = ref window.information.entry
    Swag.require(info.size == Sample.count and info.modified.isEmpty())
}
