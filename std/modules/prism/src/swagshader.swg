#global internal

using Core, Core.Math

// The file that every shader starts with.
const SwagCommon = #run swagFile("common.swg", #include("shaders/common.swg"))
const SwagCullRecords = #run swagFile("cullrecords.swg", #include("shaders/cullrecords.swg"))

// The vertex stages of the passes that cover the screen, and the file that declares what they give.
const SwagFullScreen    = #run swagFile("fullscreen.swg", #include("shaders/fullscreen.swg"))
const CoverScreenSwag   = #run stageOf("coverScreen", [SwagCommon, SwagFullScreen])
const CoverFarPlaneSwag = #run stageOf("coverFarPlane", [SwagCommon, SwagFullScreen])

// The files that several passes share.
const SwagBrdf = #run swagFile("brdf.swg", #include("lighting/shaders/brdf.swg"))
const SwagIbl  = #run swagFile("ibl.swg", #include("lighting/shaders/ibl.swg"))
const SwagAuthoredLighting = #run joined([swagFile("bakedirradiance.swg", #include("renderer/shaders/bakedirradiance.swg")),
                                          swagFile("reflectioncaptures.swg", #include("renderer/shaders/reflectioncaptures.swg")),
                                          swagFile("bakedlightvolume.swg", #include("renderer/shaders/bakedlightvolume.swg"))])
const SwagMaterialData        = #run swagFile("materialdata.swg", #include("renderer/shaders/materialdata.swg"))
const SwagLightShadows        = #run lightShadowFiles()
const SwagFrame               = #run frameFiles()
const SwagDepthCopy           = #run swagFile("depthcopy.swg", #include("renderer/screenspace/shaders/depthcopy.swg"))
const SwagFogTail             = #run swagFile("fogtail.swg", #include("renderer/postprocess/shaders/fogtail.swg"))
const SwagAlphaLayers         = #run swagFile("alphalayers.swg", #include("renderer/shaders/alphalayers.swg"))
const SwagTransparentEmission = #run swagFile("transparentemission.swg", #include("renderer/transparency/shaders/transparentemission.swg"))
const SwagVisibilityDraws     = #run swagFile("visibilitydraws.swg", #include("renderer/visibility/shaders/visibilitydraws.swg"))

private func frameFiles()->ShaderFiles
    => joined([swagFile("windfield.swg", WindSample.shaderSource()), swagFile("frame.swg", #include("renderer/shaders/frame.swg"))])

// The lights of a [[LightGrid]] and their shadows.
private func lightShadowFiles()->ShaderFiles
{
    return joined([swagFile("lights.swg", #include("lighting/shaders/lights.swg")),
                   swagFile("lightshadows.swg", #include("lighting/shaders/lightshadows.swg")),
                   swagFile("shadowpages.swg", #include("lighting/shaders/shadowpages.swg"))])
}

// Files that stages have one after the other. The executable holds each of them once, whatever the number of lists.
alias ShaderFiles = [..] const Gpu.PackedShaderFile

// Returns the files of several lists, one after the other.
//
// Call it through `#run`, as [[Gpu.shaderText]].
func joined(lists: [..] const ShaderFiles)->ShaderFiles
{
    var count = 0_u64
    for list in lists
    {
        count += list.count
    }

    if not count
    {
        return []
    }

    let result = Swag.makeSlice(cast([*] Gpu.PackedShaderFile, Memory.alloc(count * #sizeof(Gpu.PackedShaderFile))), count)
    var place  = 0_u64
    for list in lists
    {
        for file in list
        {
            result[place] = file
            place         += 1
        }
    }

    return result
}

// Returns the length of the text of files.
func lengthOf(files: ShaderFiles)->u64
{
    var result: #returntype
    for file in files
    {
        result += file.size
    }

    return result
}

// Tells whether a text is the one of files.
func isTextOf(text: string, files: ShaderFiles)->bool => text.count == lengthOf(files) and textOf(files) == text

// Returns the text of files, one after the other.
func textOf(files: ShaderFiles)->String
{
    var result: #returntype
    result.reserve(lengthOf(files))
    for file in files
    {
        file.appendTo(ref result)
    }

    return result
}

// Returns a source of shaders as the executable embeds it, without its comments.
//
// Call it through `#run`, as [[Gpu.shaderText]].
func swagFile(name: string, source: [..] const u8)->ShaderFiles
{
    var result = String.from(Gpu.SwagFileMark)
    result += name
    result += "\n"
    result += Gpu.shaderText(source)
    result += "\n"
    let file = cast(*Gpu.PackedShaderFile, Memory.alloc(#sizeof(Gpu.PackedShaderFile)))
    deref file = Gpu.PackedShaderFile.pack(result)
    return Swag.makeSlice(cast([*] const Gpu.PackedShaderFile, file), 1)
}

// Returns a shader fragment that retains the options of its compiled variant during live edits.
func swagGeneratedFile(name: string, source: [..] const u8)->ShaderFiles
    => swagFile(String.join(Gpu.SwagGeneratedFilePrefix, name).toString(), source)

// Returns a text in a storage of its own, which belongs to the compiler as for [[Gpu.shaderText]].
func kept(text: String)->string
{
    let bytes = cast([*] u8, Memory.alloc(text.length))
    Memory.copy(bytes, unwrap text.buffer, text.length)
    return Swag.makeString(bytes, text.length)
}

// Returns the text of a stage: the function `entry` of `files`, made by [[swagFile]], for the bits of its generic arguments.
func swagStage(entry: string, files: [..] const ShaderFiles, arguments: [..] const u64 = [])->String
{
    var result = String.from(Gpu.SwagEntryMark)
    result += entry
    for argument in arguments
    {
        result += Format.toString(" %", argument)
    }

    result += "\n"
    for list in files
    {
        for file in list
        {
            file.appendTo(ref result)
        }
    }

    return result
}

// Returns a stage whose text is the one of [[swagStage]], and that refers to `files` instead of copying them: the
// executable then holds each file once, whatever the number of its stages.
//
// Call it through `#run`, as [[Gpu.shaderText]].
func stageOf(entry: string, files: [..] const ShaderFiles, arguments: [..] const u64 = [])->StageSource
{
    return {text: kept(swagStage(entry, [], arguments)), files: joined(files)}
}

// Returns the first line of a stage made by [[stageOf]], for other generic arguments.
func stageWith(text: string, arguments: [..] const u64)->String
{
    let lineEnd = Utf8.indexOf(text, "\n")
    let name    = Utf8.indexOf(text, " ", Gpu.SwagEntryMark.count)
    var result  = String.from(text[0 until Math.min(name, lineEnd)])
    for argument in arguments
    {
        result += Format.toString(" %", argument)
    }

    result += text[lineEnd until text.count]
    return result
}

// Returns the text of a stage whose function `entry` is in one file, `name`, that needs no other one than the common one.
//
// Call it through `#run`, as [[Gpu.shaderText]].
func swagShader(entry, name: string, source: [..] const u8, arguments: [..] const u64 = [])->StageSource
{
    return stageOf(entry, [SwagCommon, swagFile(name, source)], arguments)
}

// Returns a vector as the shaders have it.
func vectorOf(value: Vector4)->Shading.F32x4 => [value.x, value.y, value.z, value.w]
func vectorOf(value: Vector3)->Shading.F32x3 => [value.x, value.y, value.z]

// Returns a vector of the shaders as the renderer has it.
func vector3Of(value: Shading.F32x3)->Vector3 => {value.x, value.y, value.z}
func vector4Of(value: Shading.F32x4)->Vector4 => {value.x, value.y, value.z, value.w}

// Returns a matrix as the shaders have it, whose columns are the rows of a matrix for row vectors, and the other way.
func columnsOf(matrix: Matrix4x4)->Shading.Columns4x4
{
    var result: #returntype
    Memory.copy(ref result, ref matrix, #sizeof(Matrix4x4))
    return result
}

func matrixOf(columns: Shading.Columns4x4)->Matrix4x4
{
    var result: #returntype
    Memory.copy(ref result, ref columns, #sizeof(Matrix4x4))
    return result
}

// Returns the numbers of a value for a record that starts at any word of a buffer, where a vector cannot be. Those of a matrix go
// row by row.
func numbersOf(value: Vector3)->[3] f32 => [value.x, value.y, value.z]
func numbersOf(value: Vector4)->[4] f32 => [value.x, value.y, value.z, value.w]

func numbersOf(matrix: Matrix4x4)->[16] f32
{
    var result: #returntype
    Memory.copy(ref result, ref matrix, #sizeof(Matrix4x4))
    return result
}

// Returns the planes of a frustum as the shaders read them: the normal, then the distance of each.
func planesOf(frustum: Geometry.Frustum3)->[24] f32
{
    var result: #returntype
    for plane, index in [frustum.left, frustum.right, frustum.bottom, frustum.top, frustum.near, frustum.far]
    {
        result[index * 4]     = plane.normal.x
        result[index * 4 + 1] = plane.normal.y
        result[index * 4 + 2] = plane.normal.z
        result[index * 4 + 3] = plane.distance
    }

    return result
}

// Returns the words of a record that the shaders read at any word of a buffer.
func wordsOf!{T}(record: *const T)->[..] const u32 => Swag.makeSlice(cast([*] const u32, record), #sizeof(T) / #sizeof(u32))
