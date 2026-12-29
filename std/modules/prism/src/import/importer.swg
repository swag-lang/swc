using Core, Core.Errors

// Names one 3D scene file format and the filename extensions that select it.
//
// An importer declares this once, and the registry derives extension matching from it:
// [[Prism.Scene.canLoad]] and importer selection read the same declaration. A user interface
// enumerates the formats with [[Prism.Scene.importableFormats]] to build its file filters.
public struct SceneFormat
{
    public
    {
        // Display name of the format, such as `glTF 2.0 - GL Transmission Format`.
        //
        // It is a literal with static storage and is not translated.
        name: string

        // Accepted extensions, lowercase, dot-prefixed, separated by `;`, as in `.gltf;.glb`.
        //
        // The convention is the one of [[Pixel.ImageFormat]], so a file dialog filter takes it
        // unchanged.
        extensions: string
    }
}

public impl SceneFormat
{
    // Reports whether this format claims `fileName`, by its extension alone.
    //
    // The comparison is case-insensitive and no file is opened. An empty name, or a name
    // without an extension, matches nothing.
    mtd const matches(fileName: string)->bool => .matchesExtension(lowercaseExtension(fileName))

    // Reports whether `extension`, lowercase and dot-prefixed, is one of this format's.
    mtd const matchesExtension(extension: string)->bool
    {
        if extension.count == 0
        {
            return false
        }

        var start = 0_u64
        for end in .extensions.count + 1
        {
            if end == .extensions.count or .extensions[end] == ';'
            {
                if extension == .extensions[start until end]
                {
                    return true
                }

                start = end + 1
            }
        }

        return false
    }
}

// Why the triangles of a source polygon may not be its surface.
public enum PolygonFallback
{
    None             // No fallback.
    EarTestLimit     // Clipping or checking the contour would exceed the work budget.
    NoEar            // The remaining contour has neither a usable ear nor a flat corner; it is a fan.
    SelfIntersecting // The contour crosses or folds over itself.
}

// Controls resource budgets and policies for scene import.
//
// Defaults allow the full range of byte counts and scene indices. Set smaller budgets
// before loading untrusted assets. Format validation and device limits still apply.
// Whatever the budgets, a glTF import builds no more decompressed or zero-filled data than the
// bytes it reads justify: 256 MiB, plus 1024 bytes for each byte of input. Its decoded images,
// morph targets and keyframes have a total of their own with the same bound, so that a document
// cannot multiply the bytes it names again and again.
public struct ImportOptions
{
    public
    {
        maxInputBytes:  u64 = Swag.U64.Max     // Bytes read from the file and its resources, excluding deferred files.
        maxVertices:    u64 = Swag.U32.Max     // Vertices over all primitives.
        maxIndices:     u64 = Swag.U32.Max     // Triangle indices over all primitives.
        maxNodes:       u64 = Swag.U32.Max     // Nodes in the hierarchy.
        maxInstances:   u64 = Swag.U32.Max     // Mesh instances over all instanced nodes.
        maxImagePixels: u64 = Swag.U64.Max     // Pixels in one decoded texture image.
        maxImageBytes:  u64 = Swag.U64.Max     // Bytes in one decoded texture image.

        // Block format to transcode universal textures to, such as KTX2 BasisLZ and UASTC, kept in
        // [[Prism.Scene.compressedImages]] beside their decoded image. Textures already stored as
        // BC, ASTC or ETC2 blocks keep theirs. Pass
        // [[Prism.DeviceFeatures.preferredTextureCompression]] of the device that will draw the
        // scene; `None` keeps only the decoded images.
        textureCompression: TextureCompression = .None

        // Whether file-backed images are left undecoded, their place recorded in
        // [[Prism.Scene.imageFiles]] and their entry of [[Prism.Scene.images]] left empty, so that
        // [[Prism.Renderer.upload]] streams them. This includes plain image buffer views in GLB
        // files opened by path. Data URIs and images needing a registered decoder are still
        // decoded at import, as are glossiness images, and MTL maps that need another form: a
        // channel, packed roughness and metalness, or normals made from heights.
        deferImageFiles: bool

        // Whether the geometry of primitives stored in files is left there, so that
        // [[Prism.Renderer.upload]] streams it: such a primitive keeps its material and the box
        // the file gives, and [[Prism.Primitive.deferred]] says where its arrays are read. A file
        // is a buffer file next to the document, or the binary chunk of a GLB file read by
        // [[Prism.Scene.load]]. Skinned and morphed primitives, Draco strips and Draco primitives
        // without indices, sparse accessors,
        // buffers held in data URIs and positions without the box the glTF specification requires are still read.
        deferMeshBuffers: bool

        // Enables both deferral options for glTF when the document and its local buffer and image
        // files exceed this many bytes, counting each path once. Zero leaves the explicit options
        // in control.
        deferExternalAboveBytes: u64

        // Called synchronously when an OBJ face cannot be cut into triangles exactly.
        // `face` is the zero-based index among source faces with at least three corners.
        // A handler can report the fallback or fail to reject the import.
        onPolygonFallback: maybe func||(face: u32, reason: PolygonFallback) fail

        // Whether an import fails, naming the mesh and the face, when a source polygon cannot be
        // cut into triangles exactly. Otherwise the approximate triangles are kept and
        // [[Prism.Scene.ignoredExtensions]] lists the mesh. It covers the importers that cut
        // polygons: OBJ, FBX, USD, Blender, COLLADA, PLY, text STL, Maya and GoZ. USD subdivision
        // surfaces are tessellated rather than cut, and are not covered.
        rejectPolygonFallback: bool
    }

    documentPath: string = ""     // File the document was read from, set by `Scene.load`; empty when it was given in memory.
}

// An import stopped because the work running it was asked to stop ([[Swag.isCancelled]]).
public struct ImportCancelledError
{
    public using base: Swag.BaseError     // Embedded base state.
}

// Fails with [[Prism.ImportCancelledError]], naming the `format` being read, when the work
// running the import was asked to stop.
internal func checkImportCancellation(format: string) fail
{
    if Swag.isCancelled()
    {
        fail ImportCancelledError{Errors.mkString(Format.toString("% import stopped after a cancellation request", format))}
    }
}

// Serves the resources of a host-mounted project during scene import.
//
// Resource names are relative to the mount root and use slash separators.
// A revision identifies one snapshot of the mount. A source must check the
// requested revision before serving bytes and report the current revision when
// the mount changes. All calls are synchronous on the importing thread.
public interface ISceneImportSource
{
    // Returns the revision currently visible through this mount.
    mtd revision()->u64

    // Returns the size of one resource in the requested revision.
    mtd size(name: string, revision: u64)->u64 fail

    // Fills the entire destination for the named range. Returns false for a
    // short read. The destination is borrowed only for this call.
    mtd read(name: string, revision, offset: u64, destination: [..] u8)->bool fail
}

// The project changed while the importer was reading its requested revision.
public struct ImportSourceChangedError
{
    public using base: Swag.BaseError
}

internal struct SceneImportMount
{
    source:    ISceneImportSource
    revision:  u64
    directory: string
}

internal impl SceneImportMount
{
    mtd const checkRevision() fail
    {
        if .source.revision() != .revision
        {
            fail ImportSourceChangedError{"the scene import source changed revision"}
        }
    }

    mtd const read(name: string, limit: u64)->Array!{u8} fail
    {
        try .checkRevision()
        let size = try .source.size(name, .revision)
        try checkImportCancellation("mounted scene")
        try .checkRevision()
        if size > limit
        {
            fail OverflowError{"the resource exceeds the remaining scene import budget"}
        }

        var bytes: #returntype
        bytes.resizeUninitialized(size)
        if not try .source.read(name, .revision, 0, bytes.toSlice())
        {
            try .checkRevision()
            fail InvalidFormatError{"the scene source returned an incomplete resource"}
        }

        try .checkRevision()
        return bytes
    }
}

// Reads one 3D scene file format into a [[Prism.Scene]].
//
// Register an implementation with [[Prism.Scene.registerImporter]]. [[Prism.Scene.load]] then
// selects it by content, or by extension when no importer recognizes the content.
public interface ISceneImporter
{
    // Describes the format this importer reads.
    //
    // The registry stores the result once, at registration. It is called on an importer with no
    // instance behind it, so it must return a constant and must not read the importer's state.
    mtd format()->SceneFormat

    // Reports whether `head`, the first bytes of a file, carries this format's signature.
    //
    // Like [[Prism.ISceneImporter.format]], it is called with no instance behind it. It must be
    // cheap and allocate nothing. A format without a signature returns false.
    mtd matches(head: [..] const u8)->bool

    // Imports one complete file held in `bytes`.
    //
    // Files the scene refers to are read from `baseDirectory`. When it is null, a file the format
    // cannot do without fails, and an optional material or texture is left out. The importer enforces `options` and validates every index it stores in the scene.
    // It observes [[Swag.isCancelled]] between the parts of the file it reads, and fails with
    // [[Prism.ImportCancelledError]] once the work running it is asked to stop.
    mtd load(bytes: [..] const u8, baseDirectory: maybe string, options: ImportOptions)->Scene fail
}

// Bytes of a file given to [[Prism.ISceneImporter.matches]].
private const SignatureHeadBytes = 4096_u64

// One registered importer: the format it reads, and the type that reads it.
private struct RegisteredImporter
{
    format: SceneFormat
    type:   *const Swag.TypeInfoStruct
}

// Reads the format at compile time: an interface table built here would also need the
// importer's methods, which can call back into the registry.
#[Swag.Compiler]
private func builtinImporterFormat!{T}()->SceneFormat
{
    var importer: T
    return importer.ISceneImporter.format()
}

#[Swag.Macro]
private func builtinImporter!{T}()->RegisteredImporter => {#run builtinImporterFormat!{T}(), #typeof(T)}

private const BuiltinImporters = [builtinImporter!{Gltf.Importer}(),
                                  builtinImporter!{Obj.Importer}(),
                                  builtinImporter!{Stl.Importer}(),
                                  builtinImporter!{Ply.Importer}(),
                                  builtinImporter!{ThreeMf.Importer}(),
                                  builtinImporter!{Fbx.Importer}(),
                                  builtinImporter!{Usd.Importer}(),
                                  builtinImporter!{Collada.Importer}(),
                                  builtinImporter!{ThreeDs.Importer}(),
                                  builtinImporter!{ZBrush.Importer}(),
                                  builtinImporter!{Maya.Importer}(),
                                  builtinImporter!{Blender.Importer}()]

// Returns the lowercase, dot-prefixed extension of `fileName`, or an empty string.
private func lowercaseExtension(fileName: string)->String
{
    if fileName.count == 0 or not Path.isValidPathName(fileName)
    {
        return {}
    }

    return Path.lowercaseExtension(fileName)
}

private func stateless(type: *const Swag.TypeInfoStruct)->ISceneImporter
{
    // The registry only holds types that implement the interface, so the table resolves.
    return unwrap Swag.makeInterface(null, type, ISceneImporter)
}

impl Scene
{
    private var customImporters: SharedList!{RegisteredImporter}

    // Returns the registered importer claiming the extension of `fileName`, or null.
    private func importerFor(fileName: string)->maybe *const RegisteredImporter
    {
        // A GoZ object list is known by its whole name: its extension says nothing.
        if ZBrush.isTransferList(fileName)
        {
            for ref importer in BuiltinImporters where importer.type == #typeof(ZBrush.Importer)
            {
                return importer
            }
        }

        let extension = lowercaseExtension(fileName)
        for ref importer in BuiltinImporters where importer.format.matchesExtension(extension)
        {
            return importer
        }

        for importer in customImporters where importer.format.matchesExtension(extension)
        {
            return importer
        }

        return null
    }

    // Selects by signature first. The extension breaks a tie between several signatures, and
    // is the fallback when no signature matches.
    private func selectImporter(fileName: string, bytes: [..] const u8)->*const RegisteredImporter fail
    {
        let head = bytes[until Math.min(bytes.count, SignatureHeadBytes)]
        let extensionMatch = importerFor(fileName)

        var selected:      maybe *const RegisteredImporter
        var matchCount:    u32
        var extensionSeen: bool
        for ref importer in BuiltinImporters where stateless(importer.type).matches(head)
        {
            selected      = importer
            matchCount    += 1
            extensionSeen = extensionSeen or importer == extensionMatch
        }

        for importer in customImporters where stateless(importer.type).matches(head)
        {
            selected      = importer
            matchCount    += 1
            extensionSeen = extensionSeen or importer == extensionMatch
        }

        if matchCount == 1
        {
            return unwrap selected
        }

        if extensionMatch and (matchCount == 0 or extensionSeen)
        {
            return extensionMatch
        }

        if matchCount > 1
        {
            fail InvalidFormatError{"3D scene signature matches multiple registered importers"}
        }

        fail UnsupportedFormatError{"no matching 3D scene importer"}
    }

    private func registerCustomImporter(type: *const Swag.TypeInfoStruct)
    {
        for ref importer in BuiltinImporters where importer.type == type
        {
            return
        }

        customImporters.addOnce({stateless(type).format(), type}, func|type|(importer) => importer.type == type)
    }
}

// Importer registration and content-selected loading.
public impl Scene
{
    // Registers an importer type unless it is already present.
    func registerImporter!{T}()
    {
        #assert(Reflection.hasInterface(#typeof(T), ISceneImporter))
        registerImporter(#typeof(T))
    }

    // Registers an importer described by reflection, unless that type is already registered.
    //
    // `type` must implement [[Prism.ISceneImporter]]. Registration updates the module's shared
    // registry, while other threads can load: a load already in progress keeps its importer.
    func registerImporter(type: *const Swag.TypeInfoStruct)
    {
        registerCustomImporter(type)
    }

    // Returns the format read by each registered importer, built-in ones first.
    //
    // The caller owns the result, a snapshot that later registrations do not change.
    func importableFormats()->Array!{SceneFormat}
    {
        var result: #returntype
        result.reserve(BuiltinImporters.count + customImporters.count())
        for ref importer in BuiltinImporters
        {
            result.add(importer.format)
        }

        for importer in customImporters
        {
            result.add(importer.format)
        }

        return result
    }

    // Returns whether a registered importer claims the extension of `fileName`.
    //
    // No file is opened, so a file can still fail to load.
    func canLoad(fileName: string)->bool => importerFor(fileName) != null

    // Loads the 3D scene file `fileName` with the importer its content selects.
    //
    // The extension breaks ties and is the fallback for content no importer recognizes. Files
    // the scene refers to are read from the directory of `fileName`. Fails with
    // `UnsupportedFormatError` when no importer accepts the file, and with the importer's error
    // when the file is malformed or exceeds `options`. Run as a [[Swag.Task]], the load fails
    // with [[Prism.ImportCancelledError]] soon after the task is cancelled.
    //
    // A GLB is read by range with either deferral option enabled or when the root and its external
    // inputs exceed `deferExternalAboveBytes`. The budget then covers the JSON and the ranges required
    // for import. Keep the source files unchanged and available while the renderer streams the scene.
    func load(fileName: string, options: ImportOptions = {})->Scene fail
    {
        var located = options
        located.documentPath = fileName
        let directory = Path.directoryName(fileName) orelse "."
        let deferFiles = options.deferMeshBuffers or options.deferImageFiles
        let threshold  = options.deferExternalAboveBytes
        if deferFiles or threshold
        {
            var stream = try File.open(fileName, .Open, .Read, .ReadWrite | .Delete)
            let size   = try stream.size()
            var head: [SignatureHeadBytes] u8
            let signature = head[until Math.min(size, head.count)]
            let magic     = signature[until Math.min(signature.count, #sizeof(u32))]
            if try stream.readExact(magic) and Gltf.isGlb(magic) and
               (try stream.readExact(signature[magic.count until signature.count])) and
               (try selectImporter(fileName, signature)).type == #typeof(Gltf.Importer)
            {
                return try Gltf.loadGlbFile(ref stream, size, directory, located)
            }
        }

        let bytes = try File.readAllBytes(fileName, options.maxInputBytes)
        return try decode(bytes.toSlice(), fileName, directory, located)
    }

    // Imports a glTF document held in memory and resolves its sidecars through `source`.
    //
    // Pass the document's name relative to the project root and the revision from
    // which its bytes were obtained. Sidecar bytes are read during import. The
    // source may go away when the call returns.
    func decodeMounted(bytes: [..] const u8, name: string, source: ISceneImportSource, revision: u64, options: ImportOptions = {})->Scene fail
    {
        var document: String
        if not Path.resolveContained(ref document, name) or document.isEmpty()
        {
            fail BadParameterError{"a mounted scene needs a document name inside its project"}
        }

        let importer = try selectImporter(document.toString(), bytes)
        if importer.type != #typeof(Gltf.Importer)
        {
            fail UnsupportedFormatError{"mounted scene import currently supports glTF"}
        }

        let directory = Path.directoryName(document.toString()) orelse ""
        let mount = SceneImportMount{source: source, revision: revision, directory: directory}
        try checkImportCancellation("glTF")
        try mount.checkRevision()
        var eager = options
        eager.documentPath = ""
        eager.deferMeshBuffers = false
        eager.deferImageFiles = false
        eager.deferExternalAboveBytes = 0

        var scene = try Gltf.decodeMemory(bytes, null, eager, ref mount)
        try checkImportCancellation("glTF")
        try mount.checkRevision()
        return #move scene
    }

    // Imports a 3D scene file held in memory.
    //
    // `fileName` is only an extension hint and can be empty. Files the scene refers to are read
    // from `baseDirectory`. When it is null, a required file fails, and an optional material or
    // texture is left out.
    func decode(bytes: [..] const u8, fileName: string, baseDirectory: maybe string = null, options: ImportOptions = {})->Scene fail
    {
        let importer = try selectImporter(fileName, bytes)
        let instance = Memory.new(importer.type)
        defer
        {
            if importer.type.opDrop
            {
                importer.type.opDrop(instance)
            }

            Memory.free(instance, cast(u64, importer.type.sizeof))
        }

        let itf   = unwrap Swag.makeInterface(instance, importer.type, ISceneImporter)
        var scene = try itf.load(bytes, baseDirectory, options)
        scene.limitDeferredImages(options)

        // An importer that stops early gives what it has, and that scene is not the one of the file.
        try checkImportCancellation(itf.format().name)
        return #move scene
    }
}

internal impl Scene
{
    mtd limitDeferredImages(options: ImportOptions)
    {
        let pixels = options.maxImagePixels == Swag.U64.Max ? 0 : options.maxImagePixels
        let bytes  = options.maxImageBytes == Swag.U64.Max ? 0 : options.maxImageBytes
        if not pixels and not bytes
        {
            return
        }

        for ref file in .imageFiles where not file.path.isEmpty()
        {
            if pixels
            {
                file.maxPixels = file.maxPixels ? Math.min(file.maxPixels, pixels) : pixels
            }

            if bytes
            {
                file.maxDecodedBytes = file.maxDecodedBytes ? Math.min(file.maxDecodedBytes, bytes) : bytes
            }
        }
    }
}
