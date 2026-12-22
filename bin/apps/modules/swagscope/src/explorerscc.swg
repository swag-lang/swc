#global internal

using Core

// SCC chunk IDs identify payloads independently of their directory order or display names.
func loadSccEntries(path: string, listing: *ExplorerListing) fail
{
    let revision = try File.version(path)
    var reader: Scc.Reader
    try reader.initialize(path)
    var captureKind, previewRole: Guid128
    discard Guid128.tryParse("4a67acc2-5930-4e81-81dc-d12675bc6deb", ref captureKind)
    discard Guid128.tryParse("9b5e375d-e615-4a80-8680-6c7c37f94ceb", ref previewRole)
    let capture = reader.kind() == captureKind
    for ref chunk, index in reader.chunks()
    {
        let name = capture and chunk.roleId == previewRole ?
                   Format.toString("preview-%.png", chunk.id) : Format.toString("%.bin", chunk.id)
        listing.entries.add({name: name, path: name, size: chunk.decodedSize, archiveIndex: index, chunkId: chunk.id})
    }

    try checkSccRevision(path, revision)
    listing.chunkContainer = true
    listing.chunkRevision  = revision
}

func readSccEntry(path: string, id: Guid128, revision: File.Version)->Array!{u8} fail
{
    try checkSccRevision(path, revision)
    var reader: Scc.Reader
    try reader.initialize(path)
    let chunk = reader.findChunk(id)
    if not chunk
    {
        fail Errors.BadParameterError{}
    }

    const ContentLimit = 32 * 1024 * 1024_u64
    if chunk.storedSize > ContentLimit or chunk.decodedSize > ContentLimit
    {
        fail Viewers.Archive.PreviewLimit.Bytes
    }

    var bytes = try reader.readChunk(id)
    try checkSccRevision(path, revision)
    return #move bytes
}

private func checkSccRevision(path: string, revision: File.Version) fail
{
    if not revision.sameVersion(try File.version(path))
    {
        fail Errors.InvalidFormatError{Viewers.Binary.texts().ui_ContainerChanged}
    }
}
