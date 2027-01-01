#global internal
#global namespace Viewers.Archive

using Core, Swagscope.Viewers.Binary

// Above this size, a model whose format cannot be read in part is taken to hold several objects:
// telling for certain would mean loading it a second time beside its viewer.
private func sceneProbeBytes()->u64 => Hardware.memoryShare(64 * 1024 * 1024_u64)

// The scene of one revision of a file, kept while the Explorer shows its objects.
private struct SharedScene
{
    path:    String
    version: File.Version
    scene:   Prism.Scene
    users:   u32 = 1     // Readers at work, and one more while the scene is the shared one.
}

private var g_Scene:       maybe *SharedScene
private var g_SceneLock:   Swag.Mutex     // Guards the pointer and the count of users.
private var g_SceneImport: Swag.Mutex     // Held for the time of an import, so that previews wait for one instead of repeating it.

private impl SharedScene
{
    // Gives one use back. Requires the lock.
    func release(shared: *SharedScene)
    {
        shared.users -= 1
        if not shared.users
        {
            Memory.delete(shared)
        }
    }
}

// Forgets the scene of the last explored model, unless it is the one at `keptPath`. A reader still at
// work keeps it until it ends.
func releaseModelScene(keptPath: string = "")
{
    g_SceneLock.lock()
    defer g_SceneLock.unlock()
    if let shared = g_Scene where not keptPath.count or not Path.equals(shared.path, keptPath)
    {
        g_Scene = null
        SharedScene.release(shared)
    }
}

// Borrows the shared scene for as long as it lives.
#[Swag.NoCopy]
private struct SceneLease
{
    shared: maybe *SharedScene
}

private impl SceneLease
{
    // Loads the scene of `path`, or borrows it when this revision is the shared one.
    //
    // Every preview and extraction of an object reads the whole scene, so they all use one import.
    // Images stay in their files: those that viewers read are then copied without loss.
    func open(path: string)->SceneLease fail
    {
        let version = try File.version(path)
        g_SceneImport.lock()
        defer g_SceneImport.unlock()
        try Zip.checkArchiveCancellation()
        var result = borrow(path, version)
        if result.shared
        {
            return #move result
        }

        // The former scene goes first, so that two large ones are not held together.
        releaseModelScene()
        var scene = try Prism.Scene.load(path, {deferImageFiles: true})
        try Zip.checkArchiveVersion(version, try File.version(path))

        let shared = Memory.new!{SharedScene}()
        shared.path    = path
        shared.version = version
        shared.scene   = #move scene
        shared.users   = 2
        g_SceneLock.lock()
        defer g_SceneLock.unlock()
        g_Scene       = shared
        result.shared = shared
        return #move result
    }

    func borrow(path: string, version: File.Version)->SceneLease
    {
        g_SceneLock.lock()
        defer g_SceneLock.unlock()
        var result: #returntype
        if let shared = g_Scene where shared.path == path and shared.version.sameVersion(version)
        {
            shared.users  += 1
            result.shared = shared
        }

        return #move result
    }

    mtd const scene()->*const Prism.Scene => ref .shared!.scene

    mtd opDrop()
    {
        if let shared = .shared
        {
            g_SceneLock.lock()
            defer g_SceneLock.unlock()
            SharedScene.release(shared)
            .shared = null
        }
    }
}

// Whether a node places something to see. Lights, cameras and empty meshes are no objects.
private func placesObject(scene: *const Prism.Scene, node: u32)->bool
{
    let mesh = scene.nodes[node].mesh
    return mesh != Prism.NoMesh and not scene.meshes[mesh].primitives.isEmpty()
}

// Marks the nodes that the scene reaches and that are an object, or lead to one. Returns the number of
// objects.
private func findObjects(scene: *const Prism.Scene, leading: *Array!{bool})->u64
{
    func visit(scene: *const Prism.Scene, node: u32, leading: *Array!{bool})->u64
    {
        var count = placesObject(scene, node) ? 1_u64 : 0
        for child in scene.nodes[node].children
        {
            count += visit(scene, child, leading)
        }

        leading[node] = count != 0
        return count
    }

    leading.resize(scene.nodes.count)
    leading.fill(false)
    var result: #returntype = 0_u64
    for root in scene.roots
    {
        result += visit(scene, root, leading)
    }

    return result
}

// Bounds the file that `node` would make, from the arrays and the images it needs. The real size is
// known only once it is written.
private func objectStorage(scene: *const Prism.Scene, node: u32)->u64
{
    var images: Array!{bool}
    images.resize(scene.images.count)
    images.fill(false)
    var result: #returntype = 0_u64
    for ref primitive in scene.meshes[scene.nodes[node].mesh].primitives
    {
        result += primitive.positions.count * (#sizeof(Math.Vector3) * 2 + #sizeof(Math.Vector2))
        result += primitive.indices.count * #sizeof(u32)
        if primitive.material == Prism.NoMaterial
        {
            continue
        }

        for reference in scene.materials[primitive.material].textures
        {
            let image = scene.imageOf(reference)
            if image == Prism.NoImage or images[image]
            {
                continue
            }

            images[image] = true
            let decoded = scene.images[image].pixels.count
            result += decoded or image >= scene.imageFiles.count ? decoded : scene.imageFiles[image].size
        }
    }

    return result
}

// Lists the objects of a scene under folders that follow its hierarchy.
private struct SceneListing
{
    late scene:     *const Prism.Scene
    late collector: *ContentsCollector
    leading:        Array!{bool}
}

private impl SceneListing
{
    // Lists `node` in `folder`, and what is under it in a folder of its name. A group without a name
    // adds no level.
    mtd list(node: u32, folder: string)
    {
        if not .leading[node]
        {
            return
        }

        let placed   = ref .scene.nodes[node]
        let isObject = placesObject(.scene, node)
        var title    = placed.name
        if title.isEmpty() and isObject
        {
            title = .scene.meshes[placed.mesh].name
        }

        if isObject or not title.isEmpty()
        {
            title = Viewers.PdfDocument.safeComponentName(title, Format.toString("object-%", .collector.count + 1))
        }

        .collector.folder = folder
        if isObject
        {
            .collector.offerObject(node, contentsName(title, ".usdz"), objectStorage(.scene, node))
        }

        var holds = false
        for child in placed.children
        {
            holds = holds or .leading[child]
        }

        if not holds
        {
            return
        }

        let inner = title.isEmpty() ? String.from(folder) : .collector.addFolder(title)
        for child in placed.children
        {
            .list(child, inner)
        }
    }
}

// Lists the pictures that a model file embeds.
private func collectModelPictures(path: string, kind: ContentsKind, collector: *ContentsCollector) fail
{
    switch kind
    {
    case .Gltf: try collectGltf(path, collector)
    case .Fbx:  try collectFbx(path, collector)
    default:    break
    }
}

// Tells whether the model at `path` has several objects, reading as little of it as its format allows.
private func probeObjects(path: string, kind: ContentsKind)->bool fail
{
    if kind != .Gltf and (try File.info(path)).size > sceneProbeBytes()
    {
        return true
    }

    var leading: Array!{bool}
    let scene = try Prism.Scene.load(path, {deferImageFiles: true, deferMeshBuffers: true})
    return findObjects(ref scene, ref leading) > 1
}

// Lists the objects of a 3D scene, each as a model of its own, and the pictures its file embeds.
//
// An object is a node that places a mesh. A scene of one object has nothing to take apart, so only its
// pictures are listed.
func collectModel(path: string, kind: ContentsKind, collector: *ContentsCollector) fail
    where ends collector.entries
{
    if collector.pass != .List
    {
        if not collector.converted
        {
            try collectModelPictures(path, kind, collector)
        }

        if collector.done()
        {
            return
        }

        if collector.pass == .Probe
        {
            collector.found = try probeObjects(path, kind)
        }
        else if collector.converted
        {
            let lease = #move try SceneLease.open(path)
            let node  = cast(u32, collector.locator)
            let scene = lease.scene()
            if collector.locator < scene.nodes.count and placesObject(scene, node)
            {
                collector.found = true
                collector.take(try Prism.Usd.encode(scene.isolatedObject(node), .Package))
            }
        }

        return
    }

    // A scene that cannot be read still gives its pictures.
    var lease:   SceneLease
    var failure: Swag.Error
    catch { lease = #move try SceneLease.open(path) } into failure
    try Zip.checkArchiveCancellation()

    var listing: SceneListing
    listing.collector = collector
    var objects = 0_u64
    if lease.shared
    {
        listing.scene = lease.scene()
        objects       = findObjects(listing.scene, ref listing.leading)
    }

    if objects > 1
    {
        collector.folder = Format.toString("%/", texts().ui_TexturesFolder)
    }

    try collectModelPictures(path, kind, collector)
    if not collector.count
    {
        try failure.raise()
    }

    if objects > 1
    {
        let folder = Format.toString("%/", texts().ui_ObjectsFolder)
        for root in listing.scene.roots
        {
            listing.list(root, folder)
        }
    }

    collector.folder.clear()
}
