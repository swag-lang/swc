#global private

using Core

const MiB = 1024 * 1024_u64
const GiB = 1024 * MiB

// Returns the memory of a device with one local heap of `size` bytes, `budget` of which the
// process may use and `usage` of which it uses.
func localMemory(size, budget, usage: u64)->DeviceMemory
{
    var result = DeviceMemory{heapCount: 2, measured: true}
    result.heaps[0] = {size: size, budget: budget, usage: usage, deviceLocal: true}
    result.heaps[1] = {size: 16 * GiB, budget: 12 * GiB, usage: 3 * GiB}
    return result
}

// The budgets follow the memory of the device: a larger card streams more, the memory held
// outside streaming comes off, what streams counts back in, and small devices keep a floor.
#test
{
    let small = StreamingBudgets.fromDevice(localMemory(4 * GiB, 4 * GiB, 0), 0)
    let large = StreamingBudgets.fromDevice(localMemory(24 * GiB, 24 * GiB, 0), 0)
    Swag.require(small.mesh == 1184 * MiB and small.image == 2384 * MiB)
    Swag.require(large.mesh > small.mesh * 5 and large.image > small.image * 5)
    Swag.require(small.mesh % StreamingBudgets.Granule == 0 and small.image % StreamingBudgets.Granule == 0)

    // Only the device-local heaps count.
    Swag.require(localMemory(4 * GiB, 3 * GiB, 1 * GiB).localBudget() == 3 * GiB)
    Swag.require(localMemory(4 * GiB, 3 * GiB, 1 * GiB).localUsage() == 1 * GiB)

    // A gibibyte held outside streaming leaves less; the same gibibyte streamed does not.
    let held     = StreamingBudgets.fromDevice(localMemory(4 * GiB, 4 * GiB, 1 * GiB), 0)
    let streamed = StreamingBudgets.fromDevice(localMemory(4 * GiB, 4 * GiB, 1 * GiB), 1 * GiB)
    Swag.require(held.mesh < small.mesh and held.image < small.image)
    Swag.require(streamed.mesh == small.mesh and streamed.image == small.image)

    // The budget the driver reports wins over the heap size, and a full device keeps the floors.
    let shared = StreamingBudgets.fromDevice(localMemory(24 * GiB, 4 * GiB, 0), 0)
    let full   = StreamingBudgets.fromDevice(localMemory(4 * GiB, 4 * GiB, 4 * GiB), 0)
    Swag.require(shared.mesh == small.mesh and shared.image == small.image)
    Swag.require(full.mesh == StreamingBudgets.MinMesh and full.image == StreamingBudgets.MinImage)
}

// A budget moves only when the device gives it a sixteenth more or less.
#test
{
    let current = StreamingBudgets{1024 * MiB, 2048 * MiB}
    let near    = current.follow({1056 * MiB, 2000 * MiB})
    Swag.require(near.mesh == 1024 * MiB and near.image == 2048 * MiB)
    let far = current.follow({960 * MiB, 2304 * MiB})
    Swag.require(far.mesh == 960 * MiB and far.image == 2304 * MiB)
}

// A renderer derives its budgets from the device at creation and as the device memory moves;
// a budget set explicitly stays until the renderer goes back to the device.
#test
{
    var device: RecordingDevice
    device.memory = localMemory(6 * GiB, 6 * GiB, 0)
    let gpu: IDevice = ref device
    var renderer     = expect Renderer.create(gpu, {quality: .Reference})
    let derived      = StreamingBudgets.fromDevice(device.memory, 0)
    var report       = renderer.memoryReport()
    Swag.require(report.meshBudget == derived.mesh and report.imageBudget == derived.image)
    Swag.require(not report.meshBudgetSet and not report.imageBudgetSet and report.device.localSize() == 6 * GiB)

    // Another process takes memory: the budgets shrink at the next read.
    device.memory = localMemory(6 * GiB, 3 * GiB, 0)
    renderer.followDeviceMemory()
    let smaller = StreamingBudgets.fromDevice(device.memory, 0)
    Swag.require(renderer.meshMemoryBudget == smaller.mesh and renderer.imageMemoryBudget == smaller.image)

    // A setter wins over the device until the renderer goes back to it.
    renderer.setMeshMemoryBudget(100 * MiB)
    renderer.setImageMemoryBudget(0)
    device.memory = localMemory(6 * GiB, 6 * GiB, 0)
    renderer.followDeviceMemory()
    report = renderer.memoryReport()
    Swag.require(report.meshBudget == 100 * MiB and report.imageBudget == 0)
    Swag.require(report.meshBudgetSet and report.imageBudgetSet)

    renderer.useDeviceMemoryBudgets()
    report = renderer.memoryReport()
    Swag.require(report.meshBudget == derived.mesh and report.imageBudget == derived.image)
    Swag.require(not report.meshBudgetSet and not report.imageBudgetSet)
}

// The CPU device reports one local heap of the size it is given, and counts its resources in it.
#test
{
    let device = expect CpuDevice.open({heapSize: 2 * GiB})
    defer CpuDevice.close(device)
    let gpu: IDevice = device
    let before       = gpu.memoryStatus()
    Swag.require(before.heapCount == 1 and not before.measured)
    Swag.require(before.localSize() == 2 * GiB and before.localBudget() == 2 * GiB)

    let buffer = expect gpu.createBuffer({size: 4 * MiB, usage: .Storage}, [])
    defer gpu.destroyBuffer(buffer)
    Swag.require(gpu.memoryStatus().localUsage() >= before.localUsage() + 4 * MiB)
}

// A budget warning appears with the frame that exceeds it, stays a moment after, then goes.
#test
{
    var warnings: ViewWarnings
    var memory = RendererMemory{device: localMemory(8 * GiB, 4 * GiB, 3 * GiB), meshBudget: 512 * MiB, imageBudget: GiB}
    warnings.check(memory, 1000)
    Swag.require(warnings.items.isEmpty() and warnings.revision == 0)

    memory.device = localMemory(8 * GiB, 4 * GiB, 5 * GiB)
    warnings.check(memory, 2000)
    Swag.require(warnings.items.count == 1 and warnings.has(ViewWarnings.DeviceMemoryKey))
    Swag.require(warnings.items[0].warning.severity == .Error)
    Swag.require(warnings.items[0].warning.message == "VRAM over budget: 5.00 GiB of 4.00 GiB")

    // Under the budget, but within its margin, it holds; under the margin, it waits to go.
    memory.device = localMemory(8 * GiB, 4 * GiB, 4 * GiB - 64 * MiB)
    warnings.check(memory, 4000)
    Swag.require(warnings.has(ViewWarnings.DeviceMemoryKey))
    memory.device = localMemory(8 * GiB, 4 * GiB, 3 * GiB)
    warnings.check(memory, 4000 + ViewWarnings.HoldMs - 1)
    Swag.require(warnings.has(ViewWarnings.DeviceMemoryKey))
    let revision = warnings.revision
    warnings.check(memory, 4000 + ViewWarnings.HoldMs)
    Swag.require(warnings.items.isEmpty() and warnings.revision > revision)

    // A full streaming budget warns only while it evicts what the frames need.
    memory.meshResident = 500 * MiB
    warnings.check(memory, 10_000)
    Swag.require(not warnings.has(ViewWarnings.GeometryKey))
    memory.meshEvicted = 2
    warnings.check(memory, 10_100)
    Swag.require(warnings.has(ViewWarnings.GeometryKey) and warnings.items[0].warning.severity == .Warning)

    // Evicting under nine tenths of the budget is the plan at work, not a full budget.
    memory.meshResident = 200 * MiB
    memory.meshEvicted  = 9
    warnings.check(memory, 10_200)
    Swag.require(warnings.has(ViewWarnings.GeometryKey))
    warnings.check(memory, 10_100 + ViewWarnings.HoldMs)
    Swag.require(warnings.items.isEmpty())
}

// The HUD shows the held warnings at the bottom center, and none once its warnings are off.
#test
{
    var hud:   DebugDraw.Hud
    var state: ViewHudState
    var memory = RendererMemory{device: localMemory(8 * GiB, 4 * GiB, 5 * GiB), meshBudget: 512 * MiB, imageBudget: GiB}
    state.updateWarnings(ref hud, memory, 1000)
    Swag.require(hud.warningCount() == 1 and hud.warnings[0].key == ViewWarnings.DeviceMemoryKey)
    Swag.require(hud.lineCount(.BottomCenter) == 0)

    state.settings.warnings = false
    state.updateWarnings(ref hud, memory, 1100)
    Swag.require(hud.warningCount() == 0 and state.budgets.items.count == 1)

    state.settings.warnings = true
    state.updateWarnings(ref hud, memory, 1200)
    Swag.require(hud.warningCount() == 1)

    memory.device = localMemory(8 * GiB, 4 * GiB, 1 * GiB)
    state.updateWarnings(ref hud, memory, 1300 + ViewWarnings.HoldMs)
    Swag.require(hud.warningCount() == 0)

    // A warning set again changes in place.
    hud.setWarning("custom", "First")
    hud.setWarning("custom", "Second", .Warning)
    Swag.require(hud.warningCount() == 1 and
                 hud.warnings[0].text == "Second" and
                 hud.warnings[0].severity == .Warning)
    hud.removeWarning("custom")
    Swag.require(hud.warningCount() == 0)
}

// The memory reading lists the device memory against its budget, then the streaming budgets.
#test
{
    let memory = RendererMemory{device: localMemory(8 * GiB, 6 * GiB, 1536 * MiB), meshBudget: 512 * MiB,
                                meshResident: 100 * MiB, imageBudget: 2 * GiB, imageResident: 300 * MiB}
    let runs = memoryRuns(memory)
    Swag.require(runs.device[0].text == "VRAM" and runs.device[1].text == "  1.50 GiB / 6.00 GiB")
    Swag.require(runs.geometry[0].text == "Geometry" and runs.geometry[1].text == "  100 MiB / 512 MiB")
    Swag.require(runs.images[0].text == "Images" and runs.images[1].text == "  300 MiB / 2.00 GiB")
}
