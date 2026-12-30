#global #[Swag.StrictSafety]
#global internal

using Core

// What the materials of the traced scene can do to a ray.
//
// A pass that traces has a shader for each, so that a scene pays for nothing it lacks: a scene without glass has no code for
// panes, and one whose surfaces all stop the rays never reads a material to know it. Each value also covers those before it.
enum TraceMaterials: u32
{
    Plain      // Every surface stops every ray.
    Cutout     // Some have a coverage, or let some shadow rays through.
    Panes      // Some are thin panes that rays go through.
}

const TraceMaterialCount = cast(u32, TraceMaterials.Panes) + 1

// The pipelines of a pass that traces: for each [[TraceMaterials]], the one that walks the hierarchy, then the one with ray queries.
struct TraceVariants
{
    pipelines: [2 * TraceMaterialCount] PipelineHandle
}

impl TraceVariants
{
    // Returns the place of the pipeline of a variant, created or not.
    mtd slot(materials: TraceMaterials, hardware: bool)->*PipelineHandle => ref .pipelines[2 * cast(u32, materials) + cast(u32, hardware)]

    // Returns the pipeline of a variant or, while it compiles, one that can stand in for it: a wider one, whose image is the same, else a
    // narrower one, which sees the panes that just came as surfaces. It is invalid when there is none.
    mtd const find(materials: TraceMaterials, hardware: bool)->PipelineHandle
    {
        let first = cast(u32, materials)
        for i in TraceMaterialCount
        {
            let index    = first + i < TraceMaterialCount ? first + i : TraceMaterialCount - 1 - i
            let pipeline = .pipelines[2 * index + cast(u32, hardware)]
            if pipeline.isValid()
            {
                return pipeline
            }
        }

        return {}
    }

    // Destroys the pipelines.
    mtd release(device: IDevice)
    {
        for ref pipeline in .pipelines where pipeline.isValid()
        {
            device.destroyPipeline(deref pipeline)
            deref pipeline = {}
        }
    }
}

// The stage of a pass for some materials, whose first line is made when a pipeline needs it: the program only has the widest one.
struct TraceStage
{
    text:  String     // Its first line
    files: [..] const string     // Those of the widest one
    name:  string
}

impl TraceStage
{
    // Returns the stage of `shaders`, whose only argument is a mode, for the materials of a scene. `mode` holds what the mode has
    // besides the materials, and `panes` what it has for panes.
    func of(shaders: ShaderSources, mode, panes: Shading.TraceMode, materials: TraceMaterials)->TraceStage
    {
        var wanted = mode
        switch materials
        {
        case .Plain:  wanted |= .Plain
        case .Cutout: break
        case .Panes:  wanted |= panes
        }

        return {text: stageWith(shaders.compute.text, [cast(u64, wanted)]), files: shaders.compute.files, name: shaders.name}
    }

    // Returns the stage for a pipeline. It borrows the text.
    mtd const sources()->ShaderSources => {compute: {text: .text.toString(), files: .files}, name: .name}
}
