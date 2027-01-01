#global #[Swag.StrictSafety]

#global private

using Core, Gui, Viewers

// Work is released after decoding. The temporary file keeps its storage until retirement.
#test
{
    var pool: Archive.PreviewPool
    let retained = Testing.tempFilePath("scope-reserved-", ".bin")
    let next     = Testing.tempFilePath("scope-reserved-", ".bin")
    expect pool.reserve(retained, Archive.PreviewPool.storageLimit(), Archive.PreviewPool.workLimit())

    var failure: Swag.Error
    catch pool.reserve(next, 0, 1) into failure
    Swag.require(Archive.previewFailureText(failure.value()) == Archive.texts().ui_PreviewSharedWork)
    pool.finish(retained, written: true, needsCleanup: false)

    catch pool.reserve(next, 1, 0) into failure
    Swag.require(Archive.previewFailureText(failure.value()) == Archive.texts().ui_PreviewSharedStorage)
    pool.remove(retained)
    expect pool.reserve(next, 1, 1)
    pool.finish(next, written: false, needsCleanup: false)
    expect pool.reserve(next, 1, 1)
    pool.finish(next, written: false, needsCleanup: false)
}
