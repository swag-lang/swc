#global internal

using Core

enum ProfileAssetType: string
{
    Unspecified = ""
    Texture     = "Texture"
    Mesh        = "Mesh"
}

struct ProfileInterval
{
    start, end: u64
}

impl ProfileInterval
{
    mtd finish(start: u64)
    {
        if start
        {
            .start = start
            .end   = snapshotNow()
        }
    }
}

struct StreamingPhase
{
    name:      string = ""
    interval:  ProfileInterval
    hashTicks: u64
}

struct StreamingPhases
{
    enabled: bool
    entries: Array!{StreamingPhase}
}

impl StreamingPhases
{
    mtd const now()->u64 => .enabled ? snapshotNow() : 0

    mtd finish(name: string, start: u64)
        where ends .entries
    {
        if start
        {
            .entries.add({name: name, interval: {start, snapshotNow()}})
        }
    }
}

struct StreamingSpan
{
    name:       string = ""
    thread:     u64
    start, end: u64
    asset:      String
    bytes:      u64
    assetType:  ProfileAssetType = .Unspecified
    transfer:   bool
    proxyBatch: Gpu.ProxyBuildSample
    phases:     Array!{StreamingPhase}
    loadId:     u64     // Identity of a physical load, when traced.
}

// A worker holds only the recording it started in. An old operation cannot publish into a later capture.
struct ProfileWork
{
    capture:  maybe *ProfileSnapshot
    session:  u64
    start:    u64
    name:     string = ""
    pipeline: bool
    loadId:     u64     // Identity of a physical load, when traced.
}

impl ProfileWork
{
    mtd const finish(asset: string = "", bytes: u64 = 0, assetType: ProfileAssetType = .Unspecified, phases: [..] const StreamingPhase = [], transfer: bool = false, proxyBatch: Gpu.ProxyBuildSample = {})
        where ends any ProfileSnapshot.pipelineSpans
        where ends any ProfileSnapshot.streaming
    {
        if let snapshot = .capture where snapshot.collecting.load() == .session
        {
            let end = snapshotNow()
            Sync.scopedLock(ref snapshot.streamMutex)
            if snapshot.collecting.load() != .session or end > .session + cast(u64, snapshot.durationMs) * 1_000_000
            {
                return
            }

            let spans = .pipeline ? ref snapshot.pipelineSpans : ref snapshot.streaming
            let limit = .pipeline ? ProfileSnapshot.MaxPipelineSpans : ProfileSnapshot.MaxStreamingSpans
            if spans.count < limit
            {
                var span = StreamingSpan{.name, Env.Process.currentThreadId(), .start, end, String.from(asset), bytes, assetType, transfer, proxyBatch}
                span.loadId = .loadId
                for phase in phases where phase.interval.end > phase.interval.start
                {
                    span.phases.add(phase)
                }

                spans.add(#move span)
            }
            else
            {
                snapshot.skippedStreaming += 1
            }
        }
    }
}

// A condition or event wait can straddle the start or end of a capture.
struct ProfileWait
{
    name:  string = ""
    start: u64
}
