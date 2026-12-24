using Core, Pdf

private func verifyPasswordFailure(fileName: string, password: [..] const u8, rejected: bool)
{
    var failure: Swag.Error
    discard catch Reader.open(fileName, password: password) into failure
    let error = failure.value()
    if error is PasswordError as auth
    {
        Swag.require(auth.rejected == rejected)
    }
    else
    {
        Swag.require(false, Errors.message(error))
    }
}

#test
{
    const Credential = cast([..] const u8, "scope-test")
    for revision in 2 until 7
    {
        let path = guiTestFixturePath(Format.toString("password-r%.pdf", revision).toString())
        verifyPasswordFailure(path, [], rejected: false)
        verifyPasswordFailure(path, "wrong password", rejected: true)
        var reader = #move expect Reader.open(path, password: Credential)
        Swag.require(reader.pageCount() == 2)
        Swag.require(reader.metadata().title == "Protected PDF")
        Swag.require(reader.loadInventory().permissions.revision == revision)
        var clone = #move expect reader.fork()
        let text  = expect clone.loadPageText(1)
        Swag.require(Utf8.contains(text, "Protected second page"))
    }
}

#test
{
    const Credential = cast([..] const u8, "scope-test")
    let source = expect File.readAllBytes(guiTestFixturePath("password-r6.pdf"))
    let path   = Gui.Testing.tempFilePath("protected-snapshot-", ".pdf")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, source.toSlice())

    var clone: Reader
    scope
    {
        var reader = #move expect Reader.open(path, password: Credential)
        expect File.writeAllBytes(path, "replaced")
        clone = #move expect reader.fork()
    }

    let text = expect clone.loadPageText(0)
    Swag.require(Utf8.contains(text, "Protected first page"))
}

#test
{
    var host: Testing.HeadlessHost
    host.setup(640, 450)
    let view = PdfView.create(ref host.root)
    view.resize(640, 420)
    view.applyLayout()
    let source = expect File.readAllBytes(guiTestFixturePath("password-r6.pdf"))
    let path   = Gui.Testing.tempFilePath("protected-view-", ".pdf")
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, source.toSlice())
    expect view.open(path, "scope-test")
    expect File.delete(path)
    let found = view.findTextMatches("second page")
    Swag.require(found.count == 1 and found[0].pageIndex == 1)
    view.showPage(1)
    view.close()
    Swag.require(view.pageCount() == 0)
}
