#global #[Swag.StrictSafety]
#global private
using Core

// A value shows what a `const` parameter shows, and owns arrays of its own. Its elements are behind the `const` only when the type of the
// parameter can lead to them.

struct Plane
{
    rows: u64
}

struct Channel
{
    #[Swag.View]
    bytes: [..] const u8
}

struct Source
{
    #[Swag.View]
    channels: [..] const Channel
}

struct Job
{
    source:  Source
    sources: Array!{#type [*] const u8}
    planes:  Array!{Plane}
}

// This source has a plane.
struct Layer
{
    #[Swag.Owns]
    plane: maybe *Plane
}

impl Layer
{
    mtd opDrop() { .plane = null }

    mtd const shows()->maybe *Plane => .plane
}

struct LayerJob
{
    #[Swag.View]
    layer: maybe *const Layer
    #[Swag.View]
    plane: maybe *Plane
}

func writesThePlaneOfTheSource(layer: *const Layer)
{
    let job = LayerJob{layer: layer, plane: layer.shows()}
    if let plane = job.plane
    {
        plane.rows = 1     // swc-expected-error {{strict_err_unguarded_storage}}
    }
}

func writesThePlaneOfAnElement(layers: [..] const Layer)
{
    for ref layer in layers
    {
        let job = LayerJob{layer: layer, plane: layer.shows()}
        if let plane = job.plane
        {
            plane.rows = 1     // swc-expected-error {{strict_err_unguarded_storage}}
        }
    }
}

func follow(layer: *const Layer)->LayerJob => {layer: layer, plane: layer.shows()}

func writesThePlaneOfTheJob(layer: *const Layer)
{
    let job = follow(layer)
    if let plane = job.plane
    {
        plane.rows = 1     // swc-expected-error {{strict_err_unguarded_storage}}
    }
}

func writesThePlaneOfTheJobs(first, second: *const Layer)
{
    let jobs = [follow(first), follow(second)]
    for ref job in jobs
    {
        if let plane = job.plane
        {
            plane.rows = 1     // swc-expected-error {{strict_err_unguarded_storage}}
        }
    }
}

struct Jobs
{
    #[Swag.View]
    jobs:  [4] LayerJob
    count: u64
}

impl Jobs
{
    mtd add(job: LayerJob)
        where me keeps job
    {
        .jobs[.count] = job
        .count        += 1
    }

    mtd toSlice()->[..] LayerJob
        where result from me => .jobs[until .count]
}

func writesThePlaneOfTheKeptJobs(layer: *const Layer)
{
    let job = follow(layer)
    var jobs: Jobs
    jobs.add(job)
    if let plane = jobs.toSlice()[0].plane
    {
        plane.rows = 1     // swc-expected-error {{strict_err_unguarded_storage}}
    }
}

// Right. No source leads to a plane.
func prepare(source: *const Source)->Job
{
    var job = Job{source: deref source}
    for ref channel in source.channels
    {
        job.sources.add(channel.bytes.buffer)
        job.planes.add({rows: 0})
    }

    for ref plane in job.planes
    {
        plane.rows = 1
    }

    return #move job
}

// Right.
func prepareAll(sources: [..] const Source)
{
    var jobs: Array!{Job}
    for ref source in sources
    {
        var job = prepare(source)
        jobs.add(#move job)
    }

    for ref job in jobs
    {
        for ref plane in job.planes
        {
            plane.rows += 1
        }

        job.planes.toSlice()[0].rows = 2
    }
}
