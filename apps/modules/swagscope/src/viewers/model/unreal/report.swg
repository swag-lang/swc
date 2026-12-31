#global internal
#global namespace Viewers.Model.Unreal

using Core

private const MaximumReportedIssues = 1024_u64

enum ImportResource: string
{
    Mesh          = "mesh"
    Material      = "material"
    Texture       = "texture"
    Sublevel      = "sublevel"
    ExternalActor = "externalActor"
    Blueprint     = "blueprint"
    Component     = "component"
    Lighting      = "lighting"
    Animation     = "animation"
}

enum ImportOutcome: string
{
    Unavailable        = "unavailable"
    Approximate        = "approximate"
    StockGeometry      = "stockGeometry"
    SourceGeometry     = "sourceGeometry"
    CollisionGeometry = "collisionGeometry"
    ReferencePose      = "referencePose"
}

struct ImportIssue
{
    asset:    String
    resource: ImportResource = .Mesh
    outcome:  ImportOutcome  = .Unavailable
    detail:   String
}

struct ImportReport
{
    file:               String
    placedTriangles:    u64
    levels:             u32
    instances:          u32
    externalActors:     u64
    partition:          PartitionSettings
    inlineVertices:     u64
    streamedVertices:   u64
    inlineTextureBytes: u64
    streamedImages:     u64
    streamedImageBytes: u64
    materialShaders:    u64
    missingTextures:    u64
    issues:             Array!{ImportIssue}
    unreportedCount:    u64
    cookFailures:       Array!{String}     // Why Prism could not cook some of the resources.
}

impl ImportReport
{
    mtd add(asset: string, resource: ImportResource, outcome: ImportOutcome, detail: string)
    {
        if .issues.count < MaximumReportedIssues
        {
            .issues.add({asset: String.from(asset), resource: resource, outcome: outcome, detail: String.from(detail)})
        }
        else
        {
            .unreportedCount += 1
        }
    }

    mtd finish(dependencies: #move ImportReport)
    {
        let count = Math.min(MaximumReportedIssues - .issues.count, dependencies.issues.count)
        for ref issue in dependencies.issues.toSlice()[until count]
        {
            .issues.add(#move deref issue)
        }

        .unreportedCount += dependencies.unreportedCount + dependencies.issues.count - count
        .issues.sort(func(a, b)
        {
            if a.resource != b.resource
            {
                return Utf8.compare(cast(string, a.resource), cast(string, b.resource))
            }

            return Utf8.compare(a.asset.toString(), b.asset.toString())
        })
    }
}
