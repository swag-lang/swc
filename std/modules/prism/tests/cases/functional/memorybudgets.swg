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
    Swag.require(full.mesh == 0 and full.image == 0)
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
    let device = expect Prism.openCpuDevice({heapSize: 2 * GiB, checkShaders: testShaderChecks()})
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

    // What loads or waits for memory raises nothing, for the log shows it; what failed says so.
    warnings.check({meshMissing: 16, imageMissing: 3}, 0)
    Swag.require(warnings.items.isEmpty())
    warnings.check({meshMissing: 16, meshWaitingCook: 1, imageMissing: 84, imageWaitingCook: 84}, 1)
    Swag.require(warnings.items.isEmpty())
    warnings.check({meshMissing: 2, meshFailed: 2}, 2)
    Swag.require(warnings.items.count == 1 and warnings.has(ViewWarnings.FailedKey))
    Swag.require(warnings.items[0].warning.message == "2 meshes failed to load")
    warnings.check({}, 3)
    Swag.require(warnings.items.isEmpty())
    warnings = {}
    var memory = RendererMemory{device: localMemory(8 * GiB, 4 * GiB, 3 * GiB), meshBudget: 512 * MiB, imageBudget: GiB}
    warnings.check(memory, 1000)
    Swag.require(warnings.items.isEmpty() and warnings.revision == 0)

    memory.device = localMemory(8 * GiB, 4 * GiB, 5 * GiB)
    warnings.check(memory, 2000)
    Swag.require(warnings.items.count == 1 and warnings.has(ViewWarnings.DeviceMemoryKey))
    Swag.require(warnings.items[0].warning.severity == .Error)
    Swag.require(warnings.items[0].warning.message == "VRAM over budget: 5.00 GB of 4.00 GB")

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

// The HUD shows the held warnings at the top right, and none once its warnings are off.
#test
{
    var hud:   DebugDraw.Hud
    var state: ViewHudState
    var memory = RendererMemory{device: localMemory(8 * GiB, 4 * GiB, 5 * GiB), meshBudget: 512 * MiB, imageBudget: GiB}
    state.updateWarnings(ref hud, memory, 1000)
    Swag.require(hud.warningCount() == 1 and hud.warnings[0].key == ViewWarnings.DeviceMemoryKey)
    Swag.require(hud.lineCount(.TopRight) == 0)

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

// Assets in view that failed have one warning: that of their cooks when there is one.
#test
{
    var hud:   DebugDraw.Hud
    var state: ViewHudState
    let memory = RendererMemory{meshMissing: 2, meshFailed: 2}
    state.updateWarnings(ref hud, memory, 1000)
    Swag.require(hud.warningCount() == 1 and hud.hasWarning(ViewWarnings.FailedKey))

    hud.setWarning(cookWarningKey(.Meshes), "Meshes: 2 failed", .Warning)
    state.updateWarnings(ref hud, memory, 1100)
    Swag.require(hud.warningCount() == 1 and hud.hasWarning(cookWarningKey(.Meshes)))
    Swag.require(state.budgets.has(ViewWarnings.FailedKey))

    // The cooks of the meshes say nothing of the images.
    state.updateWarnings(ref hud, {meshFailed: 2, imageFailed: 1}, 1200)
    Swag.require(hud.warningCount() == 2)

    hud.removeWarning(cookWarningKey(.Meshes))
    state.updateWarnings(ref hud, memory, 1300)
    Swag.require(hud.warningCount() == 1 and hud.hasWarning(ViewWarnings.FailedKey))
}

// The memory reading lists the device memory against its budget, then the streaming budgets.
#test
{
    let memory = RendererMemory{device: localMemory(8 * GiB, 6 * GiB, 1536 * MiB), meshBudget: 512 * MiB,
                                meshResident: 100 * MiB, imageBudget: 2 * GiB, imageResident: 300 * MiB}
    let runs = memoryRuns(memory)
    Swag.require(runs.device[0].text == "1.50 GB / 6.00 GB")
    Swag.require(runs.geometry[0].text == "100 MB / 512 MB")
    Swag.require(runs.images[0].text == "300 MB / 2.00 GB")
}

// The statistics panel lists the readings of the top right under a heading. A budget whose warning
// the HUD shows has no reading of its own, and takes it back once the warning goes.
#test
{
    var hud:   DebugDraw.Hud
    var state: ViewHudState
    let stats: FrameStats
    let size   = ViewResolution{renderWidth: 960, renderHeight: 540, outputWidth: 1920, outputHeight: 1080}
    var memory = RendererMemory{device: localMemory(8 * GiB, 4 * GiB, 1 * GiB), meshBudget: 512 * MiB, imageBudget: GiB}
    state.updateWarnings(ref hud, memory, 1000)
    state.updateReadings(ref hud, ref stats, memory, true)
    Swag.require(hud.lineCount(.TopRight) == 3 and hud.lineCount(.BottomLeft) == 1)
    state.budgets.checkQuality(size, false, 1000)
    Swag.require(state.budgets.items.isEmpty())
    state.budgets.checkQuality(size, true, 1100)
    Swag.require(state.budgets.items[0].warning.message == "Slow frames: 960x540 -> 1920x1080")
    state.updateWarnings(ref hud, memory, 1100)
    Swag.require(hud.warningCount() == 1)
    state.budgets.checkQuality(size, false, 1200)

    memory.device = localMemory(8 * GiB, 4 * GiB, 5 * GiB)
    state.updateWarnings(ref hud, memory, 2000)
    state.updateReadings(ref hud, ref stats, memory, true)
    Swag.require(hud.warningCount() == 1 and hud.lineCount(.TopRight) == 2)

    state.settings.resolution = false
    state.settings.memory     = false
    state.updateReadings(ref hud, ref stats, memory, true)
    Swag.require(hud.lineCount(.TopRight) == 0)

    state.settings.resolution = true
    state.settings.memory     = true
    memory.device             = localMemory(8 * GiB, 4 * GiB, 1 * GiB)
    state.updateWarnings(ref hud, memory, 2100 + ViewWarnings.HoldMs)
    state.nextRateAt = 0
    state.updateReadings(ref hud, ref stats, memory, true)
    Swag.require(hud.warningCount() == 0 and hud.lineCount(.TopRight) == 3)
}

// Even below the preferred minimums or after allocations from other users, both
// streaming budgets fit in the measured share.
#test
{
    for size in [0_u64, 1 * MiB, 64 * MiB, 192 * MiB]
    {
        let budgets = StreamingBudgets.fromDevice(localMemory(size, size, 0), 0)
        let share   = size - size / 8
        Swag.require(budgets.mesh == share / 3 and budgets.image == share - share / 3)
    }

    // Only a heap of the host: nothing local to share.
    var host = DeviceMemory{heapCount: 1, measured: true}
    host.heaps[0] = {size: 16 * GiB, budget: 12 * GiB, usage: 0}
    let hostOnly = StreamingBudgets.fromDevice(host, 0)
    Swag.require(hostOnly.mesh == 0 and hostOnly.image == 0)

    let underPressure = StreamingBudgets.fromDevice(localMemory(128 * MiB, 96 * MiB, 64 * MiB), 0)
    Swag.require(underPressure.mesh + underPressure.image == 20 * MiB)

    // Used past its budget, by other resources or by more than what streams: no wrap-around.
    let over = StreamingBudgets.fromDevice(localMemory(4 * GiB, 4 * GiB, 6 * GiB), 0)
    Swag.require(over.mesh == 0 and over.image == 0)
    let streamedPast = StreamingBudgets.fromDevice(localMemory(4 * GiB, 4 * GiB, 1 * GiB), 3 * GiB)
    let empty        = StreamingBudgets.fromDevice(localMemory(4 * GiB, 4 * GiB, 0), 0)
    Swag.require(streamedPast.mesh == empty.mesh and streamedPast.image == empty.image)

    for size in [768 * MiB, 1 * GiB, 1856 * MiB, 3 * GiB, 8 * GiB, 12 * GiB, 32 * GiB]
    {
        let budgets = StreamingBudgets.fromDevice(localMemory(size, size, 0), 0)
        let share   = size - size / 8
        Swag.require(budgets.mesh % StreamingBudgets.Granule == 0 and budgets.image % StreamingBudgets.Granule == 0)
        Swag.require(budgets.mesh >= StreamingBudgets.MinMesh and budgets.image >= StreamingBudgets.MinImage)
        Swag.require(budgets.image >= budgets.mesh)
        Swag.require(budgets.mesh + budgets.image <= Math.max(share, StreamingBudgets.MinMesh + StreamingBudgets.MinImage))
    }

    // Several device-local heaps add up; a device that cannot measure reports its sizes.
    var split = DeviceMemory{heapCount: 2, measured: true}
    split.heaps[0] = {size: 2 * GiB, budget: 2 * GiB, usage: 0, deviceLocal: true}
    split.heaps[1] = {size: 2 * GiB, budget: 2 * GiB, usage: 0, deviceLocal: true}
    let whole = StreamingBudgets.fromDevice(localMemory(4 * GiB, 4 * GiB, 0), 0)
    let both  = StreamingBudgets.fromDevice(split, 0)
    Swag.require(split.localSize() == 4 * GiB and both.mesh == whole.mesh and both.image == whole.image)
    var unmeasured = localMemory(4 * GiB, 4 * GiB, 0)
    unmeasured.measured = false
    let blind = StreamingBudgets.fromDevice(unmeasured, 0)
    Swag.require(blind.mesh == whole.mesh and blind.image == whole.image)
}

// The sixteenth is a bound: a change of exactly a sixteenth is followed, one byte less is not, in
// both directions; a budget at zero follows anything.
#test
{
    let current = StreamingBudgets{1024 * MiB, 2048 * MiB}
    let up      = current.follow({1024 * MiB + 64 * MiB, 2048 * MiB + 128 * MiB})
    Swag.require(up.mesh == 1088 * MiB and up.image == 2176 * MiB)
    let under = current.follow({1024 * MiB + 64 * MiB - 1, 2048 * MiB - 128 * MiB + 1})
    Swag.require(under.mesh == current.mesh and under.image == current.image)
    let down = current.follow({1024 * MiB - 64 * MiB, 2048 * MiB - 128 * MiB})
    Swag.require(down.mesh == 960 * MiB and down.image == 1920 * MiB)

    let zero = StreamingBudgets{0, 0}
    let from = zero.follow({1, StreamingBudgets.MinImage})
    Swag.require(from.mesh == 1 and from.image == StreamingBudgets.MinImage)
    let same = current.follow(current)
    Swag.require(same.mesh == current.mesh and same.image == current.image)
}

// A renderer starts with the budgets its device gives, even within a sixteenth of the budgets it
// had before it read the device; and going back to the device after a setter takes what the
// device gives, even within a sixteenth of the budget set.
#test
{
    // 1,856 MiB give 528 MiB of geometry and 1,072 MiB of images, within a sixteenth of the
    // budgets a renderer holds before it reads its device.
    var device: RecordingDevice
    device.memory = localMemory(1856 * MiB, 1856 * MiB, 0)
    let derived = StreamingBudgets.fromDevice(device.memory, 0)
    Swag.require(derived.mesh == 528 * MiB and derived.image == 1072 * MiB)

    let gpu: IDevice = ref device
    var renderer     = expect Renderer.create(gpu, {quality: .Reference})
    var report       = renderer.memoryReport()
    Swag.require(report.meshBudget == derived.mesh and report.imageBudget == derived.image)

    renderer.setMeshMemoryBudget(derived.mesh + 16 * MiB)
    renderer.setImageMemoryBudget(derived.image - 16 * MiB)
    renderer.useDeviceMemoryBudgets()
    report = renderer.memoryReport()
    Swag.require(report.meshBudget == derived.mesh and report.imageBudget == derived.image)

    // One above its usual part leaves the other only what remains of the share.
    for manual in [768 * MiB, 4 * GiB]
    {
        let left = 1624 * MiB - Math.min(1624 * MiB, manual)
        renderer.setMeshMemoryBudget(manual)
        renderer.followDeviceMemory()
        report = renderer.memoryReport()
        Swag.require(report.meshBudget == manual and report.imageBudget == left - left % StreamingBudgets.Granule)
        renderer.useDeviceMemoryBudgets()

        renderer.setImageMemoryBudget(manual + 512 * MiB)
        renderer.followDeviceMemory()
        report = renderer.memoryReport()
        let rest = 1624 * MiB - Math.min(1624 * MiB, manual + 512 * MiB)
        Swag.require(report.imageBudget == manual + 512 * MiB and report.meshBudget == rest - rest % StreamingBudgets.Granule)
        renderer.useDeviceMemoryBudgets()
    }

    // A budget set alone holds; the other one keeps following the device.
    renderer.setMeshMemoryBudget(100 * MiB)
    device.memory = localMemory(8 * GiB, 8 * GiB, 0)
    renderer.followDeviceMemory()
    let larger = StreamingBudgets.fromDevice(device.memory, 0)
    report = renderer.memoryReport()
    Swag.require(report.meshBudget == 100 * MiB and report.meshBudgetSet)
    Swag.require(report.imageBudget == larger.image and not report.imageBudgetSet)
}

// The geometry grows past its third only for the bytes it cannot drop, up to two thirds.
#test
{
    let share = 3 * GiB
    let usual = StreamingBudgets.splitShare(share)
    Swag.require(usual.mesh == 1 * GiB and usual.image == 2 * GiB)
    Swag.require(StreamingBudgets.splitShare(share, 512 * MiB) == usual)
    let larger = StreamingBudgets.splitShare(share, 1536 * MiB)
    Swag.require(larger.mesh == 1536 * MiB and larger.image == 1536 * MiB)
    let most = StreamingBudgets.splitShare(share, 8 * GiB)
    Swag.require(most.mesh == 2 * GiB and most.image == 1 * GiB)
}

// A manual target leaves only the remaining share to the other stream.
#test
{
    let memory   = localMemory(4 * GiB, 4 * GiB, 4 * GiB)
    let streamed = 2 * GiB
    let manual   = 1504 * MiB
    let meshes   = StreamingBudgets.beside(memory, streamed, ref manual, null)
    let images   = StreamingBudgets.beside(memory, streamed, null, ref manual)
    Swag.require(meshes.image == 32 * MiB and images.mesh == 32 * MiB, "an automatic floor spent the space reserved by a manual budget")
    Swag.require(meshes.mesh == manual and images.image == manual)

    let share = 1536 * MiB
    for available in [0_u64, 1, StreamingBudgets.MinMesh - 1, StreamingBudgets.MinMesh,
                      StreamingBudgets.MinImage - 1, StreamingBudgets.MinImage, 129 * MiB]
    {
        let pinned = share - available
        let mesh = StreamingBudgets.beside(memory, streamed, null, ref pinned)
        let image = StreamingBudgets.beside(memory, streamed, ref pinned, null)
        let meshRoom = available < StreamingBudgets.MinMesh ? available : available - available % StreamingBudgets.Granule
        let imageRoom = available < StreamingBudgets.MinImage ? available : available - available % StreamingBudgets.Granule
        Swag.require(mesh.mesh == meshRoom and image.image == imageRoom)
    }

    let unknown = StreamingBudgets.beside({}, 0, ref manual, null)
    Swag.require(unknown.mesh == manual and unknown.image == StreamingBudgets.MinImage)
}

// An explicit pair remains in force as available device memory moves. The
// report gives its excess above the same share used for automatic admission.
#test
{
    var device: RecordingDevice
    let gpu: IDevice = ref device
    var renderer = expect Renderer.create(gpu, {quality: .Reference})
    renderer.meshLevelBytes = 2 * GiB
    device.memory = localMemory(4 * GiB, 4 * GiB, 4 * GiB)
    renderer.setMeshMemoryBudget(1504 * MiB)
    renderer.followDeviceMemory(settle: false)
    var report = renderer.memoryReport()
    Swag.require(report.streamingShare == 1536 * MiB and report.manualOvercommit == 0)
    Swag.require(report.imageBudget == 32 * MiB and report.meshBudget == 1504 * MiB)

    // One byte of additional pressure affects the automatic budget immediately.
    device.memory.heaps[0].usage += 1
    renderer.followDeviceMemory()
    Swag.require(renderer.memoryReport().imageBudget == 32 * MiB - 1)

    renderer.setImageMemoryBudget(128 * MiB)
    renderer.followDeviceMemory()
    report = renderer.memoryReport()
    Swag.require(report.meshBudget == 1504 * MiB and report.imageBudget == 128 * MiB)
    Swag.require(report.streamingShare == 1536 * MiB - 1 and report.manualOvercommit == 96 * MiB + 1)

    renderer.setMeshMemoryBudget(Swag.U64.Max)
    renderer.setImageMemoryBudget(Swag.U64.Max)
    Swag.require(renderer.memoryReport().manualOvercommit == Swag.U64.Max)

    renderer.useDeviceMemoryBudgets()
    report = renderer.memoryReport()
    Swag.require(not report.meshBudgetSet and not report.imageBudgetSet and report.manualOvercommit == 0)
    Swag.require(report.meshBudget + report.imageBudget <= report.streamingShare)

    renderer.setMeshMemoryBudget(1504 * MiB)
    renderer.applyDeviceMemory({}, settle: false)
    report = renderer.memoryReport()
    Swag.require(report.streamingShare == 0 and report.manualOvercommit == 0)
    Swag.require(report.meshBudget == 1504 * MiB and report.imageBudget == StreamingBudgets.MinImage)
}

// A scene that holds most of device memory leaves the same room for detail
// whether its fixed bytes come from eager assets or whole streamed assets.
#test
{
    const SceneBytes = 3 * GiB
    let memory   = localMemory(4 * GiB, 4 * GiB, SceneBytes)
    let expected = StreamingBudgets.fromDevice(memory, 0)
    var device: RecordingDevice
    let gpu: IDevice = ref device
    for mode in 4
    {
        var renderer = expect Renderer.create(gpu, {quality: .Reference})
        switch mode
        {
        case 0:
            renderer.eagerMeshBytes = SceneBytes
        case 1:
            renderer.uploadedTextureBytes = SceneBytes
        case 2:
            let meshes = renderer.ensureMeshStreaming()
            meshes.wholeBytes = SceneBytes
        case 3:
            let images = ImageStreaming.create({}, null, false)
            renderer.imageStreaming = images
            images.residentBytes = SceneBytes
            images.wholeResidentBytes = SceneBytes
        }

        let geometry  = mode == 0 or mode == 2 ? SceneBytes : 0
        let imageBase = mode == 3 ? SceneBytes : 0
        renderer.applyDeviceMemory(memory, settle: false)
        var report = renderer.memoryReport()
        Swag.require(report.streamingShare == 512 * MiB, "fixed scene storage was credited to the streaming share")
        Swag.require(report.meshBudget == expected.mesh + geometry and report.imageBudget == expected.image + imageBase)
        Swag.require(report.meshFixed == geometry and report.imageFixed == SceneBytes - geometry)
        Swag.require(report.budgetBase.mesh == geometry and report.budgetBase.image == imageBase)

        // A manual budget including its own fixed assets leaves room only for detail.
        renderer.setMeshMemoryBudget(geometry + 480 * MiB)
        renderer.applyDeviceMemory(memory, settle: false)
        report = renderer.memoryReport()
        Swag.require(report.imageBudget == imageBase + 32 * MiB and report.manualOvercommit == 0)
        renderer.setImageMemoryBudget(imageBase + 48 * MiB)
        Swag.require(renderer.memoryReport().manualOvercommit == 16 * MiB)

        // With no memory left, a fresh automatic budget still covers the fixed floor.
        var full = memory
        full.heaps[0].usage += 1 * GiB
        renderer.meshBudgetSet = false
        renderer.imageBudgetSet = false
        renderer.applyDeviceMemory(full, settle: true)
        report = renderer.memoryReport()
        Swag.require(report.streamingShare == 0 and report.meshBudget == geometry and report.imageBudget == imageBase)

        renderer.releaseScene()
        renderer.applyDeviceMemory(localMemory(4 * GiB, 4 * GiB, 0), settle: false)
        report = renderer.memoryReport()
        Swag.require(report.meshFixed == 0 and report.imageFixed == 0 and report.streamingShare == 3584 * MiB)
    }
}

// Each budget warns on its own key and severity, in the order they were first raised; a warning
// raised again keeps its place and its revision unless its message changes.
#test
{
    var warnings: ViewWarnings
    var memory = RendererMemory{device: localMemory(8 * GiB, 4 * GiB, 1 * GiB), meshBudget: 512 * MiB, meshResident: 500 * MiB,
                                imageBudget: GiB, imageResident: GiB}

    // The first check sets the counts of evictions: what the upload evicted before warns nothing.
    memory.meshEvicted  = 5
    memory.imageEvicted = 5
    warnings.check(memory, 1000)
    Swag.require(warnings.items.isEmpty())

    memory.imageEvicted = 6
    warnings.check(memory, 1100)
    memory.device      = localMemory(8 * GiB, 4 * GiB, 5 * GiB)
    memory.meshEvicted = 6
    warnings.check(memory, 1200)
    var list = warnings.list()
    Swag.require(list.count == 3)
    Swag.require(list[0].key == ViewWarnings.ImageKey and
                 list[0].severity == .Warning and
                 list[0].message == "Textures reduced to fit VRAM")
    Swag.require(list[1].key == ViewWarnings.DeviceMemoryKey and list[1].severity == .Error)
    Swag.require(list[2].key == ViewWarnings.GeometryKey and list[2].message == "Meshes simplified to fit VRAM")

    // The same frame again changes nothing that shows; a moved usage changes the message.
    let revision = warnings.revision
    memory.imageEvicted = 7
    memory.meshEvicted  = 7
    warnings.check(memory, 1300)
    Swag.require(warnings.revision == revision)
    memory.device = localMemory(8 * GiB, 4 * GiB, 6 * GiB)
    warnings.check(memory, 1400)
    Swag.require(warnings.revision == revision + 1 and warnings.items[1].warning.message == "VRAM over budget: 6.00 GB of 4.00 GB")

    // A count of evictions that went down belongs to a new upload: no warning from it.
    memory.device       = localMemory(8 * GiB, 4 * GiB, 1 * GiB)
    memory.meshEvicted  = 0
    memory.imageEvicted = 0
    warnings.check(memory, 1400 + ViewWarnings.HoldMs)
    Swag.require(warnings.items.isEmpty())

    // The hold runs from the last frame that exceeded the budget.
    memory.meshEvicted = 1
    warnings.check(memory, 5000)
    memory.meshEvicted = 2
    warnings.check(memory, 6000)
    warnings.check(memory, 6000 + ViewWarnings.HoldMs - 1)
    Swag.require(warnings.has(ViewWarnings.GeometryKey))
    warnings.check(memory, 6000 + ViewWarnings.HoldMs)
    Swag.require(warnings.items.isEmpty())

    // A device that reports no local budget never warns about its memory.
    memory.device = DeviceMemory{}
    warnings.check(memory, 9000)
    Swag.require(not warnings.has(ViewWarnings.DeviceMemoryKey))
}

// The HUD shows the warnings in the order the view raised them, and drops them all when hidden.
#test
{
    var hud:   DebugDraw.Hud
    var state: ViewHudState
    var memory = RendererMemory{device: localMemory(8 * GiB, 4 * GiB, 1 * GiB), meshBudget: 512 * MiB, meshResident: 500 * MiB, imageBudget: GiB}
    state.updateWarnings(ref hud, memory, 1000)
    memory.meshEvicted = 1
    state.updateWarnings(ref hud, memory, 1100)
    memory.device = localMemory(8 * GiB, 4 * GiB, 5 * GiB)
    state.updateWarnings(ref hud, memory, 1200)
    Swag.require(hud.warningCount() == 2)
    Swag.require(hud.warnings[0].key == ViewWarnings.GeometryKey and hud.warnings[0].severity == .Warning)
    Swag.require(hud.warnings[1].key == ViewWarnings.DeviceMemoryKey and hud.warnings[1].severity == .Error)

    state.settings.visible = false
    state.updateWarnings(ref hud, memory, 1300)
    Swag.require(hud.warningCount() == 0 and state.budgets.items.count == 2)
    state.settings.visible = true
    state.updateWarnings(ref hud, memory, 1400)
    Swag.require(hud.warningCount() == 2 and hud.warnings[0].key == ViewWarnings.GeometryKey)
}

// The HUD uses the same compact units as the loading log.
#test
{
    Swag.require(Format.byteSize(0) == "0 B")
    Swag.require(Format.byteSize(4) == "4 B")
    Swag.require(Format.byteSize(64 * 1024) == "64.0 KB")
    Swag.require(Format.byteSize(MiB / 2) == "512 KB")
    Swag.require(Format.byteSize(1023 * MiB) == "1023 MB")
    Swag.require(Format.byteSize(GiB - 1) == "1.00 GB")
    Swag.require(Format.byteSize(GiB) == "1.00 GB")
    Swag.require(Format.byteSize(1536 * MiB) == "1.50 GB")
}

// The memory command's result, as a tool reads it in JSON: the heaps of the device, the budgets
// and what they hold, and each warning with its key, message and severity.
#test
{
    var report = ViewMemoryReport{memory: {device: localMemory(8 * GiB, 4 * GiB, 5 * GiB), meshBudget: 512 * MiB, meshResident: 100 * MiB,
                                           imageBudget: GiB, imageResident: 300 * MiB, meshBudgetSet: true}}
    report.warnings.add(ViewWarning{key: ViewWarnings.DeviceMemoryKey, message: "VRAM over budget: 5.00 GB of 4.00 GB"})
    let json = expect Mcp.encodeResult(report)
    for field in ["\"memory\"", "\"device\"", "\"heaps\"", "\"heapCount\":2", "\"measured\":true", "\"deviceLocal\":true",
                  "\"meshBudget\":536870912", "\"meshResident\":104857600", "\"meshBudgetSet\":true",
                  "\"imageBudget\":1073741824", "\"imageResident\":314572800", "\"imageBudgetSet\":false",
                  "\"warnings\":[{", "\"key\":\"device-memory\"", "\"message\":\"VRAM over budget: 5.00 GB of 4.00 GB\"", "\"severity\""]
    {
        Swag.require(Utf8.contains(json, field), field)
    }
}

// The HUD shows the first mistake of a watched shader file, by the name of the file, until a save corrects it.
#test
{
    var hud:    DebugDraw.Hud
    var state:  ViewHudState
    let memory: RendererMemory
    state.updateWarnings(ref hud, memory, 1000, shaders: "/src/shaders/fog.swg:22:12: error: unknown symbol 'depht'\n/src/shaders/sky.swg:4:1: error: x")
    Swag.require(hud.warningCount() == 1 and hud.warnings[0].severity == .Error)
    Swag.require(hud.warnings[0].text == "fog.swg:22:12: error: unknown symbol 'depht' (and 1 more)", hud.warnings[0].text)
    state.updateWarnings(ref hud, memory, 1001, shaders: "C:\\src\\fog.swg:1:2: a/b")
    Swag.require(hud.warningCount() == 1 and hud.warnings[0].text == "fog.swg:1:2: a/b", hud.warnings[0].text)
    state.updateWarnings(ref hud, memory, 1002)
    Swag.require(hud.warningCount() == 0)
}

// Cook pressure shares the top-right warning panel with device memory and
// expires once the scene stops recording new refusals.
#test
{
    var hud:   DebugDraw.Hud
    var state: ViewHudState
    let memory = RendererMemory{device: localMemory(8 * GiB, 4 * GiB, 5 * GiB)}
    let cooks  = Cook.CacheStats{meshCookLimited: 1, localWriteFailures: 1, localCacheFull: 1, sharedWriteFailures: 1}
    state.updateWarnings(ref hud, memory, 1000, cooks)
    Swag.require(hud.warningCount() == 4 and
                 state.budgets.has(ViewWarnings.DeviceMemoryKey) and
                 state.budgets.has(ViewWarnings.CookCacheKey) and
                 state.budgets.has(ViewWarnings.MeshCookKey) and
                 state.budgets.has(ViewWarnings.SharedCookWriteKey))
    state.updateWarnings(ref hud, memory, 1000 + ViewWarnings.HoldMs, cooks)
    Swag.require(hud.warningCount() == 1 and hud.warnings[0].key == ViewWarnings.DeviceMemoryKey)
}

// A clock far under its reference warns only while the processor is busy, and never when the system does not tell it.
#test
{
    var warnings: ViewWarnings
    warnings.checkClocks({}, {}, 1, 1000)
    warnings.checkClocks({ratio: 0.13, load: 0.1}, {ratio: 0.3}, 0.2, 1000)
    warnings.checkClocks({ratio: 0.95, load: 1}, {ratio: 0.8}, 1, 1000)
    Swag.require(warnings.items.isEmpty())
    warnings.checkClocks({ratio: 0.13, load: 0.9}, {ratio: 0.34}, 0.95, 1000)
    let list = warnings.list()
    Swag.require(list.count == 2 and list[0].message == "CPU throttled: 15% speed" and list[1].message == "GPU throttled: 35% speed")
    Swag.require(list[0].icon == .Processor and list[1].icon == .Graphics)
}
