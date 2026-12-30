#global private

using Core, Core.Math, Core.Errors

private func applyCapturePose(text: string, camera: *Prism.OrbitCamera, aspect: *f32) fail
{
    let fields = Tokenize.split(Latin1.trim(text), ' '_u8)
    if fields.count != 8
    {
        fail BadParameterError{"An Unreal capture pose needs eye XYZ, target XYZ, vertical FOV and aspect."}
    }

    var numbers: [8] f32
    for field, index in fields
    {
        let parsed = try StrConv.parseF32Invariant(field)
        if parsed.eat != field.count or not Math.isFinite(parsed.value)
        {
            fail BadParameterError{"The Unreal capture pose contains an invalid number."}
        }

        numbers[index] = parsed.value
    }

    let eye    = Vector3{numbers[0], numbers[1], numbers[2]}
    let target = Vector3{numbers[3], numbers[4], numbers[5]}
    let back   = eye - target
    let range  = back.length()
    if not Math.isFinite(range) or range <= 0 or numbers[6] <= 0 or numbers[6] >= 180 or
       numbers[7] < 0.25 or numbers[7] > 4
    {
        fail BadParameterError{"The Unreal capture pose has an invalid direction, field of view or aspect."}
    }

    let direction = back / range
    camera.target      = target
    camera.distance    = range
    camera.yaw         = Angle.fromRadians(Math.atan2(direction.x, direction.z))
    camera.pitch       = Angle.fromRadians(Math.asin(Math.clamp(direction.y, -1, 1)))
    camera.verticalFov = Angle.fromDegrees(numbers[6])
    deref aspect       = numbers[7]
}

// The project and its dependencies stay outside the test workspace.
#[Swag.TestTag("integration.unreal")]
#test
{
    let path = Env.variable("SWAGSCOPE_TEST_UNREAL_MAP")
    if path.isEmpty()
    {
        return
    }

    let capture = Env.variable("SWAGSCOPE_TEST_UNREAL_CAPTURE")
    let neutralToneCapture = Env.variable("SWAGSCOPE_TEST_UNREAL_CAPTURE_NEUTRAL_TONE")
    let captureQuality = Env.variable("SWAGSCOPE_TEST_UNREAL_CAPTURE_QUALITY")
    var requestedQuality = Prism.RenderQuality.Low
    switch captureQuality.toString()
    {
    case "", "low": break
    case "medium": requestedQuality = .Medium
    case "high": requestedQuality = .High
    default: Swag.require(false, "The Unreal capture quality must be low, medium or high.")
    }
    let reportAll = Env.variable("SWAGSCOPE_TEST_UNREAL_REPORT_ALL") == "1"
    if Env.variable("SWAGSCOPE_TEST_UNREAL_RENDER") == "1"
    {
        for path in [capture.toString(), neutralToneCapture.toString()] where path.count
        {
            Swag.require(Env.isInsideSandbox(path) or Env.isInsideCorpus(path),
                         "The Unreal capture path must be writable inside the test sandbox.")
        }

        Swag.require(neutralToneCapture.isEmpty() or (not capture.isEmpty() and neutralToneCapture != capture),
                     "The neutral tone control needs a separate path beside a primary capture.")
    }

    var opened = expect Viewers.Model.Unreal.load(path)
    let scene = ref opened.scene
    let report = ref opened.report
    Console.println("Unreal levels ", report.levels, " external actors ", report.externalActors,
                    " nodes ", scene.nodes.count, " meshes ", scene.meshes.count, " instances ", report.instances,
                    " triangles ", scene.triangleCount(), " missing ", opened.missing,
                    " substitutions ", opened.substituteMeshes, " materials ", scene.materials.count,
                    " missing materials ", opened.missingMaterials, " approximated materials ", opened.approximateMaterials,
                    " images ", scene.images.count, " missing textures ", report.missingTextures,
                    " streamed images ", report.streamedImages, " streamed bytes ", report.streamedImageBytes,
                    " streamed vertices ", report.streamedVertices, " material shaders ", report.materialShaders,
                    " issues ", report.issues.count)
    let sample = Env.variable("SWAGSCOPE_TEST_UNREAL_SEQUENCE_TIME")
    var sampleTime = 0_f32
    if not sample.isEmpty()
    {
        let parsed = expect StrConv.parseF32Invariant(sample)
        Swag.require(parsed.eat == sample.count and Math.isFinite(parsed.value) and parsed.value >= 0)
        sampleTime = parsed.value
        Swag.require(not scene.animations.isEmpty(), "The map contains no imported Unreal sequence.")
        let clip = ref scene.animations[0]
        Swag.require(sampleTime <= clip.duration())
        Console.println("Sequence ", clip.name, " channels ", clip.channels.count, " duration ", clip.duration(), " time ", sampleTime)
        let rig = Prism.AnimationRig.create(scene)
        var pose = Prism.AnimationInstance.create(ref rig)
        pose.players.add({clip: 0, time: sampleTime, looping: false, paused: true})
        pose.evaluateNodes()
        for channel in clip.channels where channel.path == .LightIntensity or channel.path == .LightColor
        {
            let light = pose.light(channel.target)
            Console.println("Sequence light ", channel.target, " ", light.kind, " ", channel.path,
                            " intensity ", light.intensity, " color ", light.color)
        }
        var shaderChannels = 0_u32
        var sampleMaterials: HashSet!{u32}
        for channel in clip.channels where channel.path == .MaterialShaderParameter
        {
            shaderChannels += 1
            if sampleMaterials.count < 8 and not sampleMaterials.contains(channel.target)
            {
                sampleMaterials.add(channel.target)
                let material = unwrap pose.material(channel.target)
                Console.println("Sequence shader ", scene.materials[channel.target].name, " parameters ", material.materialShaderParameters, " extra ", material.extraShaderParameters)
            }
        }
        Console.println("Sequence shader channels ", shaderChannels)
        Console.println("Sequence environment intensity ", pose.environmentIntensity(), " visible atmosphere ", scene.drawAtmosphere)
        for channel in clip.channels where channel.path.isTransform()
        {
            let transform = pose.nodePose(channel.target)
            Console.println("Sequence transform ", channel.target, " ", scene.nodes[channel.target].name, " ", channel.path,
                            " position ", transform.position, " orientation ", transform.rotation, " scale ", transform.scale)
        }
    }

    if reportAll
    {
        for ref shader in scene.materialShaders
        {
            Console.println("Material shader ", shader.name)
        }
    }

    for issue in report.issues where reportAll or issue.outcome != .Approximate
    {
        Console.println(issue.asset, " ", issue.detail)
    }

    Swag.require(scene.triangleCount() > 0 and not scene.bounds().isEmpty())
    for node in scene.nodes
    {
        Swag.require(node.mesh == Prism.NoMesh or node.mesh < scene.meshes.count)
    }

    for texture in scene.textures
    {
        Swag.require(texture.image == Prism.NoImage or texture.image < scene.images.count)
    }

    for file, index in scene.imageFiles where not file.path.isEmpty()
    {
        Swag.require(index < scene.images.count and scene.images[index].pixels.isEmpty())
        Swag.require(file.size > 0 and file.offset + file.size <= (expect File.info(file.path)).size)
    }

    // Decode as Prism does, within a budget of source bytes: a map can name tens of gigabytes.
    var decodeBudget = 512 * 1024 * 1024_u64
    for mesh in scene.meshes
    {
        for part in mesh.primitives where not part.deferred.isEmpty()
        {
            let file  = ref part.deferred
            let range = ref file.ranges[0]
            if range.size > decodeBudget
            {
                continue
            }

            decodeBudget -= range.size
            var source = expect File.MappedFile.open(range.path, share: .Read | .Delete)
            let region = expect source.map(range.offset, range.size)
            let decoded = expect file.decode([region.bytes()])
            // Generated tangents split vertices, never triangles.
            Swag.require(decoded.indices.count == file.indexCount)
            let bounds = decoded.bounds()
            Swag.require(bounds.min.x >= file.bounds.min.x and bounds.min.y >= file.bounds.min.y and bounds.min.z >= file.bounds.min.z)
            Swag.require(bounds.max.x <= file.bounds.max.x and bounds.max.y <= file.bounds.max.y and bounds.max.z <= file.bounds.max.z)
        }
    }

    if Env.variable("SWAGSCOPE_TEST_UNREAL_RENDER") == "1"
    {
        let view = expect Prism.View.open(shaderFallbacks: false)
        defer Prism.View.close(view)
        view.setHud({visible: false})
        let summary = Prism.SceneSummary.of(scene)
        var camera  = summary.authored
        var width = 320_u32
        var aspect = 16_f32 / 9

        let cameraName = Env.variable("SWAGSCOPE_TEST_UNREAL_CAMERA")
        var cameraIndex = Swag.U64.Max
        for ref item, index in summary.cameras.items
        {
            if cameraName.isEmpty() or item.name == cameraName
            {
                cameraIndex = index
                break
            }
        }
        Swag.require(cameraName.isEmpty() or cameraIndex != Swag.U64.Max, "The selected Unreal capture camera was not imported.")
        if cameraIndex != Swag.U64.Max
        {
            let item = ref summary.cameras.items[cameraIndex]
            camera = item.rest
            let lens = ref scene.cameras[scene.nodes[item.node].camera]
            if lens.aspect >= 0.25 and lens.aspect <= 4
            {
                aspect = lens.aspect
            }

            Console.println("Camera ", item.name, " eye ", camera.position(),
                            " yaw ", camera.yaw.toDegrees(), " pitch ", camera.pitch.toDegrees(),
                            " vertical FOV ", camera.verticalFov.toDegrees(), " aspect ", aspect)
            if camera.metering.fixed
            {
                Console.println("Camera manual exposure EV100 ", camera.metering.minEv100,
                                " compensation ", camera.metering.compensation)
            }
        }

        let pose = Env.variable("SWAGSCOPE_TEST_UNREAL_POSE")
        if not pose.isEmpty()
        {
            expect applyCapturePose(pose, ref camera, ref aspect)
        }

        camera.nearClip = Viewers.Model.Unreal.previewNearClip(camera.distance)
        Console.println("Capture eye ", camera.position(), " target ", camera.target,
                        " vertical FOV ", camera.verticalFov.toDegrees(), " aspect ", aspect)
        var settings: Prism.RenderSettings
        let quality = capture.isEmpty() ? Prism.RenderQuality.Low : requestedQuality
        let captureWidth = quality == .High ? 1280_u32 : 640_u32
        settings.setQuality(quality)
        // Keep the imported light direction and panorama when comparing with Unreal.
        settings.solarSky.enabled = scene.lights.isEmpty() and not scene.environment.isValid()
        if not capture.isEmpty()
        {
            settings.resolution.dynamic = false
            settings.resolution.maxPixels = 0
        }

        settings.volumetricFog.enabled = scene.fog.density > 0
        if Env.variable("SWAGSCOPE_TEST_UNREAL_GEOMETRY_PREVIEW") == "1"
        {
            // Inspect the imported geometry and textures on a software Vulkan adapter before
            // tracing indirect light or preparing long-distance shadow maps.
            settings.globalIllumination.enabled = false
            settings.screenSpace.enabled = false
            settings.shadows.enabled = false
            settings.volumetricFog.enabled = false
            settings.bloom.intensity = 0
        }

        opened.skyAppearance.apply(ref settings)

        if scene.environment.isValid()
        {
            settings.background = .Environment
            view.setEnvironment(#move scene.environment)
        }

        let lutSize = opened.colorGrade.lut.size
        if lutSize != 0
        {
            view.setColorLut(#move opened.colorGrade.lut)
            settings.colorLutIntensity = opened.colorGrade.intensity
        }

        opened.colorGrade.apply(ref settings)
        Console.println("Imported film curve ", settings.autoExposure.filmCurve, " color LUT size ", lutSize)
        let meter = scene.metering
        if meter.enabled and meter.minEv100 == meter.maxEv100 and not camera.metering.fixed
        {
            settings.exposure = Prism.Exposure.fromEv100(meter.minEv100).compensated(meter.compensation)
            settings.autoExposure.enabled = false
        }

        view.setRenderSettings(settings)
        view.setScene(#move opened.scene)
        if not sample.isEmpty()
        {
            view.setAnimation([Prism.AnimationPlayer{clip: 0, time: sampleTime, looping: false, paused: true}])
        }

        var stable = 0_u32
        var previousMeshes, previousImages: u32
        var memory: Prism.RendererMemory
        for index in 120
        {
            let height = cast(u32, cast(f32, width) / aspect)
            let frame = catch view.render(camera, width, height, {0, 0, 0, 1}) as error
            {
                let message = Core.Errors.message(error)
                Console.println(message)
                Swag.require(false, message)
                return
            }
            Swag.require(frame.width == cast(s32, width) and frame.height == cast(s32, height))
            let failure = view.frameFailure()
            Swag.require(failure.isEmpty(), failure)
            memory = view.memoryReport()
            // Zero missing on startup can mean that visibility has not been sampled yet.
            let sampled = (memory.meshVisible or memory.imageVisible) or
                          (not report.streamedVertices and not report.streamedImages)
            let unchanged = memory.meshVisible == previousMeshes and memory.imageVisible == previousImages
            let drawable = not memory.meshMissing and not memory.imageMissing
            let ready = capture.isEmpty() or memory.imageSettled == memory.imageVisible
            stable = sampled and unchanged and drawable and ready ? stable + 1 : 0
            previousMeshes = memory.meshVisible
            previousImages = memory.imageVisible
            if stable >= 3
            {
                if not capture.isEmpty() and width == 320
                {
                    width = captureWidth
                    stable = 0
                    continue
                }

                Console.println("Frame ", index + 1, " quality ", quality, " streamed meshes ", memory.meshVisible,
                                " images ", memory.imageVisible, " mesh bytes ", memory.meshResident,
                                " image bytes ", memory.imageResident, " settled images ", memory.imageSettled,
                                " coarse images ", memory.imageCoarse)
                if not capture.isEmpty()
                {
                    expect frame.save(capture)
                }

                if not neutralToneCapture.isEmpty()
                {
                    settings.autoExposure.filmCurve = {}
                    view.setRenderSettings(settings)
                    let control = expect view.render(camera, width, height, {0, 0, 0, 1})
                    let error = view.frameFailure()
                    Swag.require(error.isEmpty(), error)
                    expect control.save(neutralToneCapture)
                }

                return
            }
        }

        Console.println("Unreal capture residency after 120 frames, missing meshes ", memory.meshMissing,
                        " visible images ", memory.imageVisible, " missing images ", memory.imageMissing,
                        " settled images ", memory.imageSettled, " coarse images ", memory.imageCoarse)
        Swag.require(false, "Visible Unreal resources did not converge")
    }
}
