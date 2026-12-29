// Measures CPU record reservation and recording on an instrumented device.
#global private

using Core

const RecordsWarmup = 16
const TableSamples  = 512
const GraphSamples  = 96

struct RecordLoad
{
    records: u32
}

impl IRenderPass for RecordLoad
{
    mtd impl record(graph: *const RenderGraph, list: *CommandList, items: GraphItems)
    {
        for slot in .records
        {
            discard graph.writeRecord(list, items.first * 32 + slot + 1)
        }
    }
}

func checkRecords(records: *const GraphRecords, writes: u32, writers: u64)->u64
{
    if not writers
    {
        Swag.require(not records.current)
        return 0
    }

    let buffer = ref records.buffers[records.current - 1]
    Swag.require(buffer.entries.count == writers * writes)
    var checksum: u64
    for index in writers
    {
        let start = index * writes * GraphRecords.RecordBytes
        let first = deref cast(*const u32, buffer.bytes.buffer + start)
        let end = deref cast(*const u32, buffer.bytes.buffer + start + (writes - 1) * GraphRecords.RecordBytes)
        Swag.require(first == index * 32 + 1 and end == index * 32 + writes)
        checksum += first + end
    }

    return checksum
}

func replayTables(lists, writers: u32, writes: u32) fail
{
    var backend: RecordingDevice
    backend.featureSet.maxBindlessBuffers = 32_768
    let gpu: IDevice = ref backend
    var records: GraphRecords
    defer records.release(gpu)
    let first = lists - writers
    let passes: [2] GraphPassEntry = [
        {name: "idle pieces", live: true, firstList: 0, listCount: first},
        {name: "recording pieces", live: true, firstList: first, listCount: writers, recordSlots: writes},
    ]
    for sample in RecordsWarmup + TableSamples
    {
        let start = Time.monotonicTicks()
        try records.begin(gpu, passes, lists)
        let begun = Time.monotonicTicks()
        for index in writers
        {
            for slot in writes
            {
                discard records.write(first + index, cast(u32, index * 32 + slot + 1))
            }
        }

        let recorded = Time.monotonicTicks()
        try records.flush(gpu, passes)
        let flushed = Time.monotonicTicks()
        let checksum = checkRecords(ref records, writes, writers)
        records.finish([])
        let metadata = records.ranges.capacity * #sizeof(GraphRecordRange)
        if sample >= RecordsWarmup
        {
            Console.printf("record table % % % % % % % % % %\n", lists, writers, writes, sample - RecordsWarmup,
                           begun - start, recorded - begun, flushed - recorded, metadata, checksum, backend.lastFlush.size)
        }
    }
}

func replayGraph(lists, writers: u32, writes: u32) fail
{
    var backend: RecordingDevice
    backend.featureSet.timestamps = false
    backend.featureSet.maxBindlessBuffers = 32_768
    let gpu: IDevice = ref backend
    let desc = BufferDesc{size: 16, usage: .Storage}
    let buffer = try gpu.createBuffer(desc, [])
    defer gpu.destroyBuffer(buffer)
    var graph = RenderGraph{balancing: false, itemsPerList: 1}
    defer graph.release(gpu)
    var idle: RecordLoad
    var writing = RecordLoad{writes}
    let recorders: [2] IRenderPass = [ref idle, ref writing]
    for sample in RecordsWarmup + GraphSamples
    {
        backend.submissions.clear()
        backend.batches.clear()
        graph.begin()
        let intermediate = graph.createBuffer("control", desc)
        let target = graph.importBuffer("target", buffer)
        let first = graph.addPass("idle pieces", .Compute)
        graph.write(first, intermediate)
        graph.splitPass(first, lists - writers)
        let second = graph.addPass("recording pieces", .Compute, recordSlots: writes)
        graph.read(second, intermediate)
        graph.write(second, target)
        graph.splitPass(second, writers)

        let start = Time.monotonicTicks()
        let pieces = try graph.beginExecution(gpu, recorders)
        let begun = Time.monotonicTicks()
        // A declared empty control or writer pass still contributes its own list.
        let expectedLists = lists + (not writers or lists == writers ? 1 : 0)
        Swag.require(pieces == expectedLists)
        graph.recordPieces(pieces, recorders)
        let recorded = Time.monotonicTicks()
        let checksum = checkRecords(ref graph.records, writes, writers)
        let submitStart = Time.monotonicTicks()
        try graph.endExecution(gpu, recorders)
        let submitted = Time.monotonicTicks()
        Swag.require(backend.lastFlush.size == writers * writes * GraphRecords.RecordBytes)
        let records = ref graph.records
        let metadata = records.ranges.capacity * #sizeof(GraphRecordRange)
        if sample >= RecordsWarmup
        {
            Console.printf("record graph % % % % % % % % % %\n", pieces, writers, writes, sample - RecordsWarmup, begun - start,
                           recorded - begun, submitted - submitStart, metadata, checksum, backend.lastFlush.size)
        }
    }
}

#test
{
    Console.printf("record clock % workers %\n", Time.monotonicFrequency(), Swag.workerCount())
    expect replayTables(16_384, 0, 0)
    expect replayTables(16_384, 4, 6)
    expect replayTables(512, 4, 32)
    expect replayTables(512, 256, 8)
    expect replayTables(512, 512, 32)

    expect replayGraph(4_096, 0, 0)
    expect replayGraph(4_096, 4, 6)
    expect replayGraph(512, 256, 8)
    expect replayGraph(512, 512, 32)
}
