#global internal

using Core

struct WaterSpectrum
{
    rows, columns: PipelineHandle
}

impl WaterSpectrum
{
    const Size        = 64_u32
    const Bands       = 3_u32
    const Source      = #run shaderText(#include("shaders/waterspectrum.comp"))
    const RowsSwag    = #run swagShader("transformWaterSpectrum", "waterspectrum.swg", #include("shaders/waterspectrum.swg"), [0])
    const ColumnsSwag = #run swagShader("transformWaterSpectrum", "waterspectrum.swg", #include("shaders/waterspectrum.swg"), [1])

    func supported(features: DeviceFeatures)->bool
    {
        return features.compute and
               features.storageBuffers and
               features.storageTextures and
               TextureFormat.Rgba16Float.supportsStorage()
    }

    mtd prepare(device: IDevice) fail
    {
        if not .rows.isValid()
        {
            .rows = try device.createComputePipeline({shaders: {glslCompute: Source, swagCompute: RowsSwag, name: "water FFT rows"},
                                                      pushConstantBytes: cast(u32, #sizeof(Shading.WaterSpectrumPush))})
        }

        if not .columns.isValid()
        {
            var source = String.from("#define WATER_FFT_COLUMNS\n")
            source   += Source
            .columns = try device.createComputePipeline({shaders: {glslCompute: source.toString(), swagCompute: ColumnsSwag, name: "water FFT columns"},
                                                         pushConstantBytes: cast(u32, #sizeof(Shading.WaterSpectrumPush))})
        }
    }

    mtd release(device: IDevice)
    {
        for pipeline in [.rows, .columns] where pipeline.isValid()
        {
            device.destroyPipeline(pipeline)
        }

        deref me = {}
    }

    // The spectra of the two axes share a transposed buffer. Their images live only
    // through the surface draw, so the graph can reuse their storage across bodies.
    mtd const declare(graph: *RenderGraph, row, column: *WaterSpectrumPass, parameters: Shading.WaterSpectrumPush)
    {
        let frequencies = graph.createBuffer("water spectrum intermediate", {size: Size * Size * Bands * #sizeof(Shading.F32x4), usage: .Storage})
        deref row = {pipeline: .rows, frequencies: frequencies, parameters: parameters}
        let transformed = graph.addPass("water FFT rows", .Compute)
        graph.use(transformed, frequencies, .StorageWrite)
        deref column = {pipeline: .columns, frequencies: frequencies, parameters: parameters}
        for band in Bands
        {
            column.cascades[band] = graph.createTexture("water displacement cascade", {Size, Size, format: .Rgba16Float, mipmaps: false, storage: true})
        }

        let resolved = graph.addPass("water FFT columns", .Compute)
        graph.read(resolved, frequencies)
        for image in column.cascades
        {
            graph.use(resolved, image, .StorageWrite)
        }
    }
}

struct WaterSpectrumPass
{
    pipeline:    PipelineHandle
    frequencies: GraphResource
    cascades:    [WaterSpectrum.Bands] GraphResource
    parameters:  Shading.WaterSpectrumPush
}

impl IRenderPass for WaterSpectrumPass
{
    mtd impl record(graph: *const RenderGraph, commands: *CommandList, _: GraphItems)
    {
        var push = .parameters
        push.tables[0] = graph.bufferDescriptor(.frequencies).index
        for image, band in .cascades where image.isValid()
        {
            push.tables[band + 1] = graph.storageDescriptor(image).index
        }

        commands.setPipeline(.pipeline)
        commands.setPushConstants(push)
        commands.dispatch(WaterSpectrum.Size, WaterSpectrum.Bands)
    }
}
