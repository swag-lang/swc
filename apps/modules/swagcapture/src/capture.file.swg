using Core, Core.Serialization, Pixel

impl Capture
{
    // Returns the name a reader knows the capture by: the title they gave it, the application it
    // was taken from, the picture it is linked to, or its file; empty for a capture that has none
    // of them yet. The library file name is generated, so an opened picture keeps its own name.
    mtd const displayName()->String
    {
        if not .title.isEmpty()
        {
            return .title
        }

        if not .sourceApplication.isEmpty()
        {
            return .sourceApplication
        }

        if not .linkedImage.isEmpty()
        {
            return Path.fileNameWithoutExtension(.linkedImage) orelse ""
        }

        return Path.fileNameWithoutExtension(.file) orelse ""
    }

    // Returns the name a rename starts from: the one the capture is shown under, or nothing when
    // that is only the generated name of its library file.
    mtd const editableName()->String
    {
        var result    = .displayName()
        let generated = Path.fileNameWithoutExtension(.file) orelse ""
        if result == generated
        {
            result.clear()
        }

        return result
    }

    // Marks the capture as modified and out of step with its linked image, and refreshes the
    // editor and the recent strip, except during an interactive drag.
    mtd hasChanged()
    {
        .changed        = true
        .linkedUpToDate = false
        .exportStamp    = 0

        // During an interactive form drag this runs twice per mouse move (undo() +
        // pushUndo()). The full-view invalidate here would repaint every form and the
        // recent-thumbnail strip each frame, defeating the partial invalidate the
        // interactive gestures do (GizmoRect.apply, the body drag and the create drag
        // in Capture.mouse). Skip the heavy refresh while dragging; it is done once
        // when the drag ends (see Capture.mouse / endInteractiveMove).
        if .interactiveMove
        {
            return
        }

        // A form that just left the capture loses its retained rendering here, before
        // its memory can be recycled by a later allocation.
        .pruneFormCaches()

        let editView = .editView
        if not editView
        {
            return
        }

        editView.invalidate()
        editView.main.captureHasChanged()
    }

    // Called once when an interactive form move/resize ends, to refresh the toolbar
    // state / recent strip / full view that hasChanged() skipped during the drag.
    mtd endInteractiveMove()
    {
        if not .interactiveMove
        {
            return
        }

        .interactiveMove = false
        .hasChanged()
    }

    private func sccId(text: string)->Guid128
    {
        var result: Guid128
        let valid = Guid128.tryParse(text, ref result)
        Swag.assert(valid)
        return result
    }

    private func containerKind()->Guid128      => sccId("4a67acc2-5930-4e81-81dc-d12675bc6deb")
    private func tagBinModelType()->Guid128    => sccId("ab4a39ca-26b8-424b-ad99-5336a0255825")
    private func splitModelType()->Guid128     => sccId("87a1eef5-500b-463f-86a6-28437869f810")
    private func formImageRole()->Guid128      => sccId("cff0643e-83f8-4423-a1f0-04ac8d761652")
    private func tagBinImageType()->Guid128    => sccId("f82a6014-8c76-404c-a361-9eb3b2b038d9")
    private func tagBinMetadataType()->Guid128 => sccId("737a0b71-0334-49db-925c-886925c82436")
    private func pngType()->Guid128            => sccId("9722207f-3561-44a9-bf04-3c8c5238c919")
    private func modelRole()->Guid128          => sccId("6e677ece-9001-44bf-94cd-6721bdd7c339")
    private func previewRole()->Guid128        => sccId("9b5e375d-e615-4a80-8680-6c7c37f94ceb")
    private func backgroundRole()->Guid128     => sccId("648e64f2-ca4b-43ef-8076-6e0dd0523ec5")
    private func originalRole()->Guid128       => sccId("7206ea20-cd74-4832-afa9-0ce33c7699cd")

    // Returns whether `file` is named like a capture.
    //
    // A folder listing asks this once per row, and looking inside a file to answer it costs one
    // open per row: invisible on a warm local disk, and eighteen seconds over a library of seven
    // hundred captures a virus scanner reads through first. A row takes its answer from the name,
    // which is what names are for; the file itself is looked at when one is opened, moved or
    // deleted.
    func isFileName(file: string)->bool => Path.lowercaseExtension(file) == CaptureFileExtension

    // Returns whether `file` is named like a capture and holds one, rather than another
    // document using the SCC extension.
    func isFile(file: string)->bool
    {
        if not isFileName(file)
        {
            return false
        }

        var reader: Scc.Reader
        catch reader.initialize(file) { return false }
        return reader.kind() == containerKind()
    }

    private func decodeValue!{T}(bytes: [..] const u8, schema: Guid128)->*T fail
    {
        let value = Memory.new!{T}()
        defer #fail Memory.delete(value)
        try TagBin.decodeNamed(bytes, value, T, schema)
        return value
    }

    private func encodeSplitModel(model: *const CaptureFileModel,
                                  images: *Array!{CaptureFormImageChunk},
                                  references: maybe *const HashTable!{u64, Guid128} = null)->Array!{u8} fail
    {
        let replace = func|images, references|(data: *const void, type: typeinfo, value: *Value)->bool fail
        {
            if type != Image
            {
                return false
            }

            let image = cast(*const Image, data)
            if references
            {
                if let id = references.tryFind(cast(u64, image))
                {
                    deref value = Value.fromBytes(id.value.bytes)
                    return true
                }
            }

            if not image.pixels.count
            {
                return false
            }

            let id = Guid128.random()
            images.add({id, deref image})
            deref value = Value.fromBytes(id.bytes)
            return true
        }

        return try TagBin.encodeNamed(model, CaptureFileModel, splitModelType(), replace)
    }

    private func addFormImages(writer: *Scc.Writer, images: [..] const CaptureFormImageChunk) fail
    {
        let role  = formImageRole()
        let codec = Scc.deflateCodecId()
        for ref image in images
        {
            let options = Scc.ChunkOptions{id: image.id, roleId: role, codecId: codec, flags: .Required}
            discard try SccImage.add(writer, ref image.image, options)
        }
    }

    private func decodeModel(reader: *Scc.Reader,
                             info: *const Scc.ChunkInfo,
                             references: maybe *HashTable!{u64, Guid128} = null)->*CaptureFileModel fail
    {
        let bytes = try reader.readChunk(info.id)
        if info.typeId != splitModelType()
        {
            if info.typeId != tagBinModelType()
            {
                fail Core.Errors.InvalidFormatError{"Capture model uses an unsupported format"}
            }

            return try decodeValue!{CaptureFileModel}(bytes.toSlice(), info.typeId)
        }

        let role    = formImageRole()
        let restore = func|reader, references, role|(data: *void, type: typeinfo, value: *const Value)->bool fail
        {
            if type != Image or value.valueKind() != .Bytes
            {
                return false
            }

            let bytes = try value.asBytes()
            if bytes.count != #sizeof(Guid128)
            {
                fail Core.Errors.InvalidFormatError{"Capture model has an invalid image reference"}
            }

            var id: Guid128
            Memory.copy(ref id, bytes.storage(), bytes.count)
            let info = reader.findChunk(id)
            if not info or info.typeId != SccImage.descriptorType() or info.roleId != role
            {
                fail Core.Errors.InvalidFormatError{"Capture model references a missing image"}
            }

            let image = cast(*Image, data)
            if references
            {
                references.add(cast(u64, image), id)
            }
            else
            {
                deref image = try SccImage.read(reader, id)
            }

            return true
        }

        let model = Memory.new!{CaptureFileModel}()
        defer #fail Memory.delete(model)
        try TagBin.decodeNamed(bytes.toSlice(), model, CaptureFileModel, splitModelType(), restore)
        return model
    }

    // The part of the capture the library reads without decoding the image.
    private mtd libraryMetadata()->CaptureLibraryMetadata
    {
        var result: #returntype
        result.width             = .width
        result.height            = .height
        result.linkedImage       = .linkedImage
        result.linkedUpToDate    = .linkedUpToDate
        result.sourceKind        = .sourceKind
        result.capturedAt        = .capturedAt
        result.sourceApplication = .sourceApplication
        result.sourceExecutable  = .sourceExecutable
        result.sourceWindowTitle = .sourceWindowTitle
        result.sourceWindowClass = .sourceWindowClass
        result.favorite          = .favorite
        result.rating            = .rating
        result.media             = .media
        result.duration          = .keptDuration()
        return result
    }

    // The part of the capture its file stores.
    private mtd fileModel()->CaptureFileModel
    {
        var result: #returntype
        result.width             = .width
        result.height            = .height
        result.widthOrg          = .widthOrg
        result.heightOrg         = .heightOrg
        result.backImagePos      = .backImagePos
        result.forms             = .forms
        result.nextStepIndex     = .nextStepIndex
        result.nextGroupId       = .nextGroupId
        result.linkedImage       = .linkedImage
        result.linkedUpToDate    = .linkedUpToDate
        result.title             = .title
        result.sourceKind        = .sourceKind
        result.capturedAt        = .capturedAt
        result.sourceApplication = .sourceApplication
        result.sourceExecutable  = .sourceExecutable
        result.sourceWindowTitle = .sourceWindowTitle
        result.sourceWindowClass = .sourceWindowClass
        result.tags              = .tags
        result.favorite          = .favorite
        result.rating            = .rating
        result.media             = .media
        result.timeline          = .timeline
        return result
    }

    // Creates a capture from the metadata the library reads without decoding the image.
    private func fromLibraryMetadata(metadata: CaptureLibraryMetadata, manifest: *const Scc.Manifest)->*Capture
    {
        with let result = Memory.new!{Capture}()
        {
            .width             = metadata.width
            .height            = metadata.height
            .linkedImage       = metadata.linkedImage
            .linkedUpToDate    = metadata.linkedUpToDate
            .title             = manifest.name
            .sourceKind        = metadata.sourceKind
            .capturedAt        = metadata.capturedAt
            .sourceApplication = metadata.sourceApplication
            .sourceExecutable  = metadata.sourceExecutable
            .sourceWindowTitle = metadata.sourceWindowTitle
            .sourceWindowClass = metadata.sourceWindowClass
            .tags              = manifest.tags
            .favorite          = metadata.favorite
            .rating            = metadata.rating
            .media             = metadata.media
            .timeline.duration = metadata.duration
        }

        return result
    }

    // Creates a capture from what its file stored, taking over the forms of `model`.
    private func fromFileModel(model: *CaptureFileModel)->*Capture
    {
        with let result = Memory.new!{Capture}()
        {
            .width             = model.width
            .height            = model.height
            .widthOrg          = model.widthOrg
            .heightOrg         = model.heightOrg
            .backImagePos      = model.backImagePos
            .forms             = #move model.forms
            .nextStepIndex     = model.nextStepIndex
            .nextGroupId       = model.nextGroupId
            .linkedImage       = #move model.linkedImage
            .linkedUpToDate    = model.linkedUpToDate
            .title             = #move model.title
            .sourceKind        = model.sourceKind
            .capturedAt        = model.capturedAt
            .sourceApplication = #move model.sourceApplication
            .sourceExecutable  = #move model.sourceExecutable
            .sourceWindowTitle = #move model.sourceWindowTitle
            .sourceWindowClass = #move model.sourceWindowClass
            .tags              = #move model.tags
            .favorite          = model.favorite
            .rating            = model.rating
            .media             = model.media
            .timeline          = model.timeline
        }

        return result
    }

    mtd save() fail
    {
        if not .changed or .isPrivate()
        {
            return
        }

        // A scheduled save may still be writing this same file; land it first so the
        // two writes cannot interleave. Its outcome is superseded by this save.
        discard g_CaptureSaves.flush(.file)

        let job = try .snapshotSave()
        defer Memory.delete(job)
        try writeScc(job)
        .changed = false
    }

    // Schedules the automatic save. The snapshot is taken here, on the interface
    // thread, then a job worker produces the container and atomically replaces the
    // file, so editing never waits on compression or disk. `newFile` names the first save of a
    // capture, which enters the index of the library once its file exists.
    mtd scheduleSave(newFile = false) fail
    {
        if .isPrivate()
        {
            return
        }

        Swag.assert(not g_CaptureSaves.pending)
        let job = try .snapshotSave()
        job.newFile = newFile
        g_CaptureSaves.adopt(job)
        job.task.submit(func|job|()
        {
            catch writeScc(job)
            {
                job.failed = true
            }
        })

        .changed = false
    }

    // Writes a newly recovered video document without touching the live editor's save lane.
    // The caller owns this detached capture and has verified the document does not exist.
    internal mtd saveRecoveredDocument() fail
    {
        if File.exists(.file)
        {
            fail Core.Errors.BadParameterError{"the recovered capture document already exists"}
        }

        let job = try .snapshotSave()
        defer Memory.delete(job)
        try writeScc(job)
        .changed = false
    }

    // Captures everything a save writes, so the file can be produced without reading
    // the live capture again. Runs on the interface thread: the document model is
    // encoded now because the forms may change under a worker, and the images are
    // copied because a later crop or flatten may replace them while a job still encodes.
    private mtd snapshotSave(target: string = "", duplicate = false)->*CaptureSaveJob fail
    {
        // A library preview holds no pixels: written as a document, it would erase its picture.
        if .previewOnly
        {
            fail Core.Errors.BadParameterError{"a capture loaded as a preview cannot be saved"}
        }

        var metadata = .libraryMetadata()
        var model    = .fileModel()
        if duplicate
        {
            metadata.linkedImage.clear()
            metadata.linkedUpToDate = true
            model.linkedImage.clear()
            model.linkedUpToDate = true
        }

        var profileBytes = try TagBin.encodeNamed(ref metadata, CaptureLibraryMetadata, tagBinMetadataType())
        var images: Array!{CaptureFormImageChunk}
        var modelBytes   = try encodeSplitModel(ref model, ref images)

        let job = Memory.new!{CaptureSaveJob}()
        job.file                    = target.count == 0 ? .file : String.from(target)
        job.manifest.profileVersion = .isTimed() ? CaptureProfileVersion : CapturePictureProfileVersion
        job.manifest.name           = .title
        job.manifest.createdAt      = .capturedAt
        job.manifest.modifiedAt     = Time.DateTime.now()
        job.manifest.tags           = .tags
        job.manifest.profileData    = #move profileBytes
        job.modelBytes              = #move modelBytes
        job.formImages              = #move images
        job.preview                 = .preview

        // The frames of a timed capture stay in their own file, which a save never rewrites.
        if .isTimed()
        {
            return job
        }

        // An unchanged background is copied from the file as stored. Only the automatic or
        // explicit save of this document reuses it: the save lane writes that file in order.
        if target.count == 0 and not duplicate and .savedBackgroundStored()
        {
            job.backChunk = .savedBackChunk
            job.origChunk = .savedOrigChunk
            job.reuseBack = true
            return job
        }

        job.backImg  = .backImg
        job.backOrig = .backImgOriginal
        if .backImg.isValid()
        {
            job.backChunk = Guid128.random()
        }

        if .backImgOriginal.isValid()
        {
            job.origChunk = Guid128.random()
        }

        if target.count == 0 and not duplicate
        {
            .savedBackKnown    = true
            .savedBackRevision = .backRevision
            .savedBackChunk    = job.backChunk
            .savedOrigChunk    = job.origChunk
        }

        return job
    }

    // Returns whether the file still holds the chunks the last save wrote for the current
    // background. A failed or overtaken save, or a file replaced outside the application,
    // leaves other chunks there, and the pixels are then encoded again.
    private mtd savedBackgroundStored()->bool
    {
        if not .savedBackKnown or .savedBackRevision != .backRevision
        {
            return false
        }

        if .backImg.isValid() == .savedBackChunk.isNull() or .backImgOriginal.isValid() == .savedOrigChunk.isNull()
        {
            return false
        }

        var reader: Scc.Reader
        catch reader.initialize(.file)
        {
            return false
        }

        defer reader.close()
        if reader.kind() != containerKind()
        {
            return false
        }

        let type = SccImage.descriptorType()
        return storedChunkIs(ref reader, .savedBackChunk, backgroundRole(), type) and
               storedChunkIs(ref reader, .savedOrigChunk, originalRole(), type)
    }

    // Whether a null `id` is absent, or the chunk `id` exists with `role`.
    private func storedChunkIs(reader: *Scc.Reader, id: Guid128, role, type: Guid128)->bool
    {
        if id.isNull()
        {
            return true
        }

        let info = reader.findChunk(id)
        return info != null and info.roleId == role and info.typeId == type
    }

    // Freezes the active editor state for a duplicate without saving or changing the original.
    mtd snapshotDuplicate(target: String)->*CaptureSaveJob fail
        => try .snapshotSave(target, duplicate: true)

    // Produces the SCC container from a snapshot and atomically replaces the target
    // file. Runs on a job worker for the automatic save, inline for a synchronous
    // one; it must only touch the snapshot, never the live capture.
    private func writeScc(job: *CaptureSaveJob) fail
    {
        var writer: Scc.Writer
        writer.initialize(containerKind())
        deref writer.manifest() = #move job.manifest

        let typeModel      = splitModelType()
        let typePng        = pngType()
        let roleModel      = modelRole()
        let roleBackground = backgroundRole()
        let roleOriginal   = originalRole()
        let rolePreview    = previewRole()
        let codecDeflate   = Scc.deflateCodecId()
        let modelId        = try writer.addChunk(job.modelBytes.toSlice(), {typeId: typeModel, roleId: roleModel, codecId: codecDeflate, flags: .Required | .Metadata})
        try addFormImages(ref writer, job.formImages.toSlice())

        var variants: Array!{Guid128}
        if job.reuseBack
        {
            // The file is replaced only by `saveAtomic` below, so the stored bytes are read
            // first and the reader is closed before the new container lands.
            var reader: Scc.Reader
            try reader.initialize(job.file)
            defer reader.close()
            for id in [job.backChunk, job.origChunk] where not id.isNull()
            {
                let info = reader.findChunk(id)
                if not info
                {
                    fail Core.Errors.InvalidFormatError{"Capture background chunk is missing"}
                }

                if info.typeId == SccImage.descriptorType()
                {
                    try SccImage.copyStored(ref writer, ref reader, id)
                }
                else
                {
                    let stored = try reader.readStoredChunk(id)
                    try writer.addStoredChunk(stored.toSlice(), info)
                }

                variants.add(id)
            }
        }
        else
        {
            if job.backImg.isValid()
            {
                let options = Scc.ChunkOptions{id: job.backChunk, roleId: roleBackground,
                                               codecId: codecDeflate, flags: .Required}
                variants.add(try SccImage.add(ref writer, ref job.backImg, options))
            }

            if job.backOrig.isValid()
            {
                let options = Scc.ChunkOptions{id: job.origChunk, roleId: roleOriginal,
                                               codecId: codecDeflate}
                variants.add(try SccImage.add(ref writer, ref job.backOrig, options))
            }
        }

        if job.preview.isValid()
        {
            var bytes = try Png.encodeToBytes(job.preview)
            variants.add(try writer.addChunk(bytes.toSlice(), {typeId: typePng, roleId: rolePreview, flags: .Streamable}))
        }

        var entry: Scc.Entry
        entry.id            = Guid128.random()
        entry.kind          = .File
        entry.name          = Path.fileName(job.file) orelse ""
        entry.tags          = writer.manifest().tags
        entry.primaryChunk  = modelId
        entry.variantChunks = #move variants
        writer.manifest().entries.add(#move entry)
        try writer.saveAtomic(job.file)
    }

    // Changes library metadata without decoding or recompressing the background, original or
    // preview images. The model chunk is rewritten so older readers see the same values as the
    // manifest; every other stored chunk keeps its exact bytes and identifier.
    // `unlink` removes the link to an external image.
    func updateFileMetadata(file: String, title: maybe string = null, tags: maybe *const Array!{String} = null, favorite: maybe *const bool = null, rating: maybe *const u8 = null, unlink = false, link: string = "", linkUpToDate = false) fail
    {
        if title == null and
           not tags and
           not favorite and
           not rating and
           not unlink and
           link.count == 0
        {
            return
        }

        try rewriteFileMetadata(file, file, title, tags, favorite, rating, false, unlink, link, linkUpToDate)
    }

    // Duplicates a document with a fresh container identity, keeping encoded images and media
    // bytes while removing the copy's link to an external image.
    func duplicateDocument(source: String, target: String) fail
    {
        if Path.equals(source, target)
        {
            fail Core.Errors.BadParameterError{"a capture cannot duplicate itself"}
        }

        defer #fail discard catch deleteFiles(target)
        try duplicateCompanions(target, source)
        try rewriteFileMetadata(source, target, null, null, null, null, true, true)
    }

    // Writes a duplicate of a live, possibly unsaved editor snapshot on a worker.
    func duplicateSnapshot(source: String, snapshot: *CaptureSaveJob) fail
    {
        let target = snapshot.file
        if Path.equals(source, target)
        {
            fail Core.Errors.BadParameterError{"a capture cannot duplicate itself"}
        }

        defer #fail discard catch deleteFiles(target)
        try duplicateCompanions(target, source)
        try writeScc(snapshot)
    }

    private func rewriteFileMetadata(source: String, target: String, title: maybe string, tags: maybe *const Array!{String}, favorite: maybe *const bool, rating: maybe *const u8, duplicate: bool, unlink: bool, link: string = "", linkUpToDate = false) fail
    {
        var reader: Scc.Reader
        try reader.initialize(source)
        if reader.kind() != containerKind()
        {
            fail Core.Errors.InvalidFormatError{}
        }

        if reader.manifest().profileVersion > CaptureProfileVersion
        {
            fail Core.Errors.InvalidVersion{wantedVersion: CaptureProfileVersion, foundVersion: reader.manifest().profileVersion}
        }

        let modelInfo = reader.findRole(modelRole())
        if not modelInfo
        {
            fail Core.Errors.InvalidFormatError{}
        }

        var references: HashTable!{u64, Guid128}
        let model = try decodeModel(ref reader, modelInfo, ref references)
        defer Memory.delete(model)
        defer freeForms(model.forms)

        if title != null
        {
            model.title = title
        }

        if tags
        {
            model.tags = deref tags
        }

        if favorite
        {
            model.favorite = deref favorite
        }

        if rating
        {
            model.rating = deref rating
        }

        if unlink
        {
            model.linkedImage.clear()
            model.linkedUpToDate = true
        }
        else if link.count
        {
            model.linkedImage    = link
            model.linkedUpToDate = linkUpToDate
        }

        var writer: Scc.Writer
        writer.copyHeaderFrom(ref reader)
        if duplicate
        {
            writer.setIdentity(Guid128.random(), 1)
        }
        else
        {
            if reader.generation() == Swag.U64.Max
            {
                fail Core.Errors.OverflowError{"Capture container generation cannot advance"}
            }

            writer.setIdentity(reader.id(), reader.generation() + 1)
        }

        writer.manifest().modifiedAt = Time.DateTime.now()

        if duplicate
        {
            for ref entry in writer.manifest().entries
            {
                entry.name = Path.fileName(target) orelse ""
            }
        }

        if title != null
        {
            writer.manifest().name = title
        }

        if tags
        {
            writer.manifest().tags = deref tags
            for ref entry in writer.manifest().entries where entry.primaryChunk == modelInfo.id
            {
                entry.tags = deref tags
            }
        }

        let metadataBytes = reader.manifest().profileData.toSlice()
        if not TagBin.hasSignature(metadataBytes)
        {
            fail Core.Errors.InvalidFormatError{"Capture library metadata uses an unsupported format"}
        }

        if favorite or rating or unlink or link.count
        {
            let metadata = try decodeValue!{CaptureLibraryMetadata}(metadataBytes, tagBinMetadataType())
            defer Memory.delete(metadata)

            if favorite
            {
                metadata.favorite = deref favorite
            }

            if rating
            {
                metadata.rating = deref rating
            }

            if unlink
            {
                metadata.linkedImage.clear()
                metadata.linkedUpToDate = true
            }
            else if link.count
            {
                metadata.linkedImage    = link
                metadata.linkedUpToDate = linkUpToDate
            }

            writer.manifest().profileData = try TagBin.encodeNamed(metadata, CaptureLibraryMetadata, tagBinMetadataType())
        }

        var images: Array!{CaptureFormImageChunk}
        let encodedModel = try encodeSplitModel(model, ref images, ref references)
        for ref chunk in reader.chunks()
        {
            if chunk.id == modelInfo.id
            {
                var options: Scc.ChunkOptions
                options.id      = chunk.id
                options.typeId  = splitModelType()
                options.roleId  = chunk.roleId
                options.codecId = chunk.codecId
                options.flags   = chunk.flags
                discard try writer.addChunk(encodedModel.toSlice(), options)
            }
            else
            {
                try copyCaptureChunk(ref writer, ref reader, chunk)
            }
        }

        try addFormImages(ref writer, images.toSlice())

        reader.close()
        try writer.saveAtomic(target)
    }

    private func copyCaptureChunk(writer: *Scc.Writer, reader: *Scc.Reader, chunk: *const Scc.ChunkInfo) fail
    {
        if (chunk.roleId == backgroundRole() or chunk.roleId == originalRole()) and
           chunk.typeId == tagBinImageType()
        {
            let image   = try readImage(reader, chunk)
            let options = Scc.ChunkOptions{id: chunk.id, roleId: chunk.roleId, codecId: chunk.codecId, flags: chunk.flags}
            discard try SccImage.add(writer, ref image, options)
            return
        }

        let stored = try reader.readStoredChunk(chunk.id)
        try writer.addStoredChunk(stored.toSlice(), chunk)
    }

    // Reads a stored background or original image.
    private func readImage(reader: *Scc.Reader, chunk: *const Scc.ChunkInfo)->Image fail
    {
        if chunk.typeId == SccImage.descriptorType()
        {
            return try SccImage.read(reader, chunk.id)
        }

        if chunk.typeId != tagBinImageType()
        {
            fail Core.Errors.InvalidFormatError{"Capture image uses an unsupported format"}
        }

        let bytes = try reader.readChunk(chunk.id)
        let image = try decodeValue!{Image}(bytes.toSlice(), chunk.typeId)
        defer Memory.delete(image)
        return #move deref image
    }

    private mtd readBackgrounds(reader: *Scc.Reader) fail
    {
        let background = reader.findRole(backgroundRole())
        if background
        {
            .backImg = try readImage(reader, background)
        }

        let original = reader.findRole(originalRole())
        if original
        {
            .backImgOriginal = try readImage(reader, original)
        }

        // Pixels read without loss are those of the file, so a save that comes before any
        // background change copies the stored chunks instead of encoding them again.
        .savedBackKnown = true
        if background
        {
            .savedBackChunk = background.id
        }

        if original
        {
            .savedOrigChunk = original.id
        }
    }

    // Loads an SCC capture, or its library metadata and preview when `preview` is set.
    //
    // The caller owns the non-null result and releases it with [[Core.Memory.delete]].
    // `deferPreviewDecode` keeps the encoded preview until it is needed.
    func load(file: String, preview = false, deferPreviewDecode = false)->*Capture fail
    {
        var reader: Scc.Reader
        try reader.initialize(file)
        if reader.kind() != containerKind()
        {
            fail Core.Errors.InvalidFormatError{}
        }

        if reader.manifest().profileVersion > CaptureProfileVersion
        {
            fail Core.Errors.InvalidVersion{wantedVersion: CaptureProfileVersion, foundVersion: reader.manifest().profileVersion}
        }

        var capture: *Capture
        if preview
        {
            let bytes    = reader.manifest().profileData.toSlice()
            let metadata = try decodeValue!{CaptureLibraryMetadata}(bytes, tagBinMetadataType())
            defer Memory.delete(metadata)
            metadata.sanitize()
            capture = fromLibraryMetadata(deref metadata, reader.manifest())
        }
        else
        {
            let info = reader.findRole(modelRole())
            if not info
            {
                fail Core.Errors.InvalidFormatError{}
            }

            let model = try decodeModel(ref reader, info)
            defer Memory.delete(model)
            capture = fromFileModel(model)
        }

        // A chunk that cannot be read past this point leaves no capture to the caller.
        defer #fail Memory.delete(capture)

        if not preview
        {
            try capture.readBackgrounds(ref reader)
        }

        let previewInfo = reader.findRole(previewRole())
        if previewInfo
        {
            var imageBytes = try reader.readChunk(previewInfo.id)
            if deferPreviewDecode
            {
                capture.previewBytes = #move imageBytes
            }
            else
            {
                capture.preview = try Png.decode(imageBytes.toSlice())
            }
        }

        capture.file        = file
        capture.previewOnly = preview
        for itf in capture.forms
        {
            itf.setup(capture)
        }

        reader.close()

        if not preview and capture.isTimed()
        {
            capture.openMedia()
        }

        return capture
    }
}
