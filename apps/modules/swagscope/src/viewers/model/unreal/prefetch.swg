#global internal
#global namespace Viewers.Model.Unreal

using Core

// Actor packages read ahead of the one the scene takes. The window bounds the packages that stay
// mapped, and leaves the workers enough files to hide the latency of a cold disk.
const ActorWindow = 512_u64

// Source bytes of the meshes decoded together. A mesh decoded whole needs a workspace that follows
// its source, so the meshes of a window are read in groups of this size.
private const MeshGroupBytes = 512 * 1024 * 1024_u64

// The part of an import in progress.
enum ImportStage: u32
{
    Opening       // The map and its project are being opened.
    Actors        // The actor packages of the map are being placed.
    Meshes        // The mesh packages that these actors place are being read.
    Finishing     // The lighting and the summary of the scene are being prepared.
}

// How far an import has come. The importer writes it, and any thread reads it.
struct ImportProgress
{
    stage:  Swag.AtomicValue!{u32}     // An [[ImportStage]].
    actors: Swag.AtomicValue!{u32}     // Actor packages placed.
    total:  Swag.AtomicValue!{u32}     // Actor packages found.
    meshes: Swag.AtomicValue!{u32}     // Mesh packages read.
}

// One actor package read ahead.
struct ActorPackage
{
    path:    String
    package: Package
    problem: String            // Why the package could not be opened; empty when it is open.
    meshes:  Array!{ActorMesh}
}

// A mesh that an actor package places.
struct ActorMesh
{
    asset:    String     // Long name of the mesh package.
    skeletal: bool
}

// One mesh package read ahead.
struct PreparedMesh
{
    asset:    String
    path:     String
    skeletal: bool
    package:  Package
    index:    u64
    mesh:     ImportedMesh
    workspace: u64     // About how many bytes the read of the mesh needs.
    opened:   bool
    ready:    bool     // Whether `mesh` holds the geometry; the scene reads the others itself.
}

// Opens the packages of `actors` on the workers, and lists the meshes that each one places.
func openActors(actors: [..] ActorPackage)
{
    parallel for |actors| index in actors.count
    {
        let actor = ref actors[index]
        catch
        {
            actor.package = try Package.loadWhole(actor.path)
            listActorMeshes(ref actor.package, ref actor.meshes)
        } as error
        {
            actor.problem = String.from(Errors.message(error))
        }
    }
}

// Reads the geometry of `meshes` on the workers.
//
// A mesh that fails is left to the scene, which reads it again and reports the reason.
func readMeshes(meshes: [..] PreparedMesh, progress: maybe *ImportProgress)
{
    parallel for |meshes| index in meshes.count
    {
        let prepared = ref meshes[index]
        catch
        {
            prepared.package = try Package.load(prepared.path)
            let expected = prepared.skeletal ? "SkeletalMesh" : "StaticMesh"
            for object, at in prepared.package.exports where prepared.package.className(object) == expected
            {
                prepared.index     = at
                prepared.workspace = meshWorkspace(ref prepared.package, at)
                prepared.opened = true
                break
            }
        }
        {
            prepared.opened = false
        }
    }

    var first = 0_u64
    while first < meshes.count and not Swag.isCancelled()
    {
        var last  = first
        var bytes = 0_u64
        while last < meshes.count and (last == first or bytes + meshes[last].workspace <= MeshGroupBytes)
        {
            bytes += meshes[last].workspace
            last  += 1
        }

        let group = meshes[first until last]
        parallel for |group, progress| index in group.count
        {
            let prepared = ref group[index]
            if prepared.opened
            {
                catch
                {
                    prepared.mesh  = try readMesh(ref prepared.package, prepared.index)
                    prepared.ready = true
                }
                {
                    prepared.ready = false
                }
            }

            if progress
            {
                discard progress.meshes.add(1)
            }
        }

        first = last
    }
}

private func listActorMeshes(package: *const Package, meshes: *Array!{ActorMesh})
{
    for object in package.exports where not (object.flags & 0x30)
    {
        let kind     = package.className(object)
        let skeletal = kind == "SkeletalMeshComponent"
        if not skeletal and kind != "StaticMeshComponent" and not isInstancedMesh(kind)
        {
            continue
        }

        var component: Component
        catch
        {
            try readComponent(package, object, ref component)
        }
        {
            continue
        }

        if component.mesh < 0
        {
            var asset = package.importPath(component.mesh)
            if not asset.isEmpty()
            {
                meshes.add({#move asset, skeletal})
            }
        }
    }
}
