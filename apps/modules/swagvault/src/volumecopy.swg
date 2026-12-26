#global #[Swag.StrictSafety]

using Core

// Whether `copied` carries the size, attributes, times, and security descriptor of `original`.
private func sameMetadata(copied, original: *const Node)->bool
{
    return copied.size == original.size and
           copied.attributes == original.attributes and
           copied.creationTime == original.creationTime and
           copied.lastAccessTime == original.lastAccessTime and
           copied.lastWriteTime == original.lastWriteTime and
           copied.changeTime == original.changeTime and
           Core.Crypto.constantTimeEqual(copied.security.toSlice(), original.security.toSlice())
}

// Streams a namespace into another volume without writing plaintext to the host filesystem.
struct VolumeCopy
{
    files: u64
    bytes: u64
}

impl VolumeCopy
{
    // Copies the children of `parent` under `prefix`, file contents included, through a buffer
    // cleared after use.
    mtd copyDirectory(source, target: *Volume, parent: u64, prefix: string) fail
        where ends any Node.blocks
        where ends target.blocks.deferredFree
        where ends target.metadataTouched
        where ends target.blocks.free
        where ends target.touched
        where ends target.metadataPages
        where ends target.nodeLookup
        where ends target.removed
        where ends target.nodes
        where ends target.touchedSet
        where ends target.metadataTouchedSet
    {
        for node in source.nodes where node.id != RootNodeId and node.parentId == parent
        {
            let path = Format.toString("%\\%", prefix, node.name)
            let id   = try target.createNode(path, node.isDirectory(), node.attributes & ~FileAttributeReadOnly, node.security.toSlice())
            if node.isDirectory()
            {
                try .copyDirectory(source, target, node.id, path)
            }
            else
            {
                var buffer: Array!{u8}
                buffer.resize(MaximumIoBatchBlocks * BlockSize)
                defer Core.Crypto.secureClear(buffer.toSlice())
                var offset = 0_u64
                while offset < node.size
                {
                    let count = Math.min(buffer.count, node.size - offset)
                    if (try source.readNode(node.id, offset, buffer[until count])) != count
                    {
                        fail volumeError(.Io)
                    }

                    if (try target.writeNode(id, offset, buffer[until count], false, false)) != count
                    {
                        fail volumeError(.Io)
                    }

                    offset += count
                    .bytes += count
                }

                .files += 1
            }

            with let copied = unwrap target.nodeById(id)
            {
                .attributes     = node.attributes
                .creationTime   = node.creationTime
                .lastAccessTime = node.lastAccessTime
                .lastWriteTime  = node.lastWriteTime
                .changeTime     = node.changeTime
            }

            target.touch(id)
            try target.commit()
        }
    }

    // Reopening before verification tests the durable data and every namespace entry.
    mtd verifyDirectory(source, target: *Volume, parent: u64, prefix: string) fail
    {
        for node in source.nodes where node.id != RootNodeId and node.parentId == parent
        {
            let path  = Format.toString("%\\%", prefix, node.name)
            let found = target.resolve(path)
            if not found
            {
                fail volumeError(.Io)
            }

            if not sameMetadata(found, node)
            {
                fail volumeError(.Io)
            }

            if node.isDirectory()
            {
                try .verifyDirectory(source, target, node.id, path)
            }
            else
            {
                var original, restored: Array!{u8}
                original.resize(MaximumIoBatchBlocks * BlockSize)
                restored.resize(original.count)
                defer Core.Crypto.secureClear(original.toSlice())
                defer Core.Crypto.secureClear(restored.toSlice())
                var offset = 0_u64
                while offset < node.size
                {
                    let count = Math.min(original.count, node.size - offset)
                    if (try source.readNode(node.id, offset, original[until count])) != count or
                       (try target.readNode(found.id, offset, restored[until count])) != count or
                       not Core.Crypto.constantTimeEqual(original[until count], restored[until count])
                    {
                        fail volumeError(.Io)
                    }

                    offset += count
                }
            }
        }
    }
}

#static if #hastag("vault.hidden-copy")
{
    // Dedicated repository harness: paths and credentials come from the child environment, never
    // from command-line arguments or a configuration file. The source is opened read only.
    func runHiddenCopy() fail
        where ends any Node.blocks
    {
        let sourcePath     = Env.variable("SWAG_VAULT_COPY_SOURCE")
        let targetPath     = Env.variable("SWAG_VAULT_COPY_TARGET")
        var outerPassword  = Env.variable("SWAG_VAULT_COPY_PASSWORD")
        var hiddenPassword = Env.variable("SWAG_VAULT_COPY_HIDDEN_PASSWORD")
        defer Core.Crypto.secureClear(outerPassword.toSlice())
        defer Core.Crypto.secureClear(hiddenPassword.toSlice())
        if sourcePath.isEmpty() or
           targetPath.isEmpty() or
           outerPassword.isEmpty() or
           hiddenPassword.isEmpty()
        {
            fail volumeError(.InvalidInput)
        }

        Console.println("Opening source read only...")
        var source = try Volume.open(sourcePath, outerPassword.toSlice(), true)
        Console.println("Source entries: ", source.nodes.count, "; capacity: ", source.containerSize)

        // Keep the source capacity for future hidden files and a further GiB for ordinary files.
        let hiddenSize = source.containerSize
        let reserve    = 1_u64 * 1024 * 1024 * 1024
        let outerSize  = DataOffset + hiddenSize + (reserve / BlockSize + 16) * BlockRecordSize
        Console.println("Creating outer container; hidden capacity: ", hiddenSize, "; outer reserve: ", reserve)
        var outer = try Volume.create(targetPath, outerPassword.toSlice(), outerSize)
        outer.close()
        var target = try Volume.createHidden(targetPath, outerPassword.toSlice(), hiddenPassword.toSlice(), hiddenSize, outerReserve: reserve)

        Console.println("Copying files into the hidden volume...")
        var copier = VolumeCopy{}
        try copier.copyDirectory(ref source, ref target, RootNodeId, "")
        try target.checkpoint()
        target.close()

        Console.println("Reopening and comparing every copied byte...")
        var verified = try Volume.open(targetPath, hiddenPassword.toSlice(), true)
        if verified.nodes.count != source.nodes.count
        {
            fail volumeError(.Io)
        }

        try copier.verifyDirectory(ref source, ref verified, RootNodeId, "")
        verified.close()

        Console.println("Checking ordinary writes with hidden protection enabled...")
        var protected = try Volume.open(targetPath, outerPassword.toSlice(), protectionPassword: hiddenPassword.toSlice())
        let marker    = try protected.createNode("\\readme.txt", false, FileAttributeNormal, "")
        let text      = "Private virtual drive.\n"
        discard try protected.writeNode(marker, 0, text, false, false)
        try protected.commit()
        protected.close()

        var finalCheck = try Volume.open(targetPath, hiddenPassword.toSlice(), true)
        try copier.verifyDirectory(ref source, ref finalCheck, RootNodeId, "")
        Console.println("PASS: ", copier.files, " files; ", copier.bytes, " bytes verified; source unchanged.")
    }
}
