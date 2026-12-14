#global if #command == Swag.CompilerCommand.Test
#global internal

using Core

// Name of the Khronos validation layer the integration tests run under.
const ValidationLayerName = "VK_LAYER_KHRONOS_validation"

// Validation errors reported since the process started; every test requires it unchanged.
var g_ValidationErrors: u32

#[Swag.CallingConvention(.C)]
func onDebugMessage(severity: VkDebugUtilsMessageSeverityFlagBitsEXT,
                    _: VkDebugUtilsMessageTypeFlagsEXT,
                    data: maybe *const VkDebugUtilsMessengerCallbackDataEXT,
                    _: maybe *void)->VkBool32
{
    if severity & .VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT
    {
        discard Swag.atomicAdd(ref g_ValidationErrors, 1)
        let message = data ? data.pMessage : null
        Console.printf("vulkan validation error: %\n", message ? cast(string, cast(const cstring, message)) : "")
    }

    return VK_FALSE
}

// Returns the module's test root for test cases stored under cases/<type>.
func testSourceRoot(loc: Swag.SourceCodeLocation = #callerlocation)->String
{
    var directory = Path.directoryName(loc.fileName)
    while directory != null
    {
        if Path.fileName(directory) == "cases" or Path.fileName(directory) == "helpers"
        {
            return unwrap Path.directoryName(directory)
        }

        directory = Path.directoryName(directory)
    }

    Swag.require(false, "test source is outside cases or helpers")
    return ""
}

// Returns the path of the fixture `fileName` under the test data directory.
func testFixturePath(fileName: string, loc = #callerlocation)->String
{
    let extension = Path.extension(fileName) orelse ""
    Swag.require(extension.count > 1)
    let fixtureRoot   = Path.combine(testSourceRoot(loc), "fixtures")
    let extensionRoot = Path.combine(fixtureRoot, String.toLower(extension[1 to]))
    let path          = Path.combine(extensionRoot, fileName)
    Swag.require(File.exists(path))
    return path
}

// A Vulkan 1.3 instance and device with one graphics and compute queue, under validation.
//
// The device enables dynamic rendering and synchronization2. Dropping the context waits for
// the device, destroys it, and fails the test when validation reported an error.
#[Swag.NoCopy]
struct TestContext
{
    loader:      Vulkan.Loader
    instance:    VkInstance
    vki:         Vulkan.InstanceTable
    messenger:   VkDebugUtilsMessengerEXT
    physical:    VkPhysicalDevice
    device:      VkDevice
    vkd:         Vulkan.DeviceTable
    queueFamily: u32
    queue:       VkQueue
    errors:      u32
}

impl TestContext
{
    mtd opDrop()
    {
        if .device != cast(VkDevice, 0)
        {
            discard .vkd.vkDeviceWaitIdle(.device)
            .vkd.vkDestroyDevice(.device, null)
        }

        if .messenger != cast(VkDebugUtilsMessengerEXT, 0)
        {
            .vki.vkDestroyDebugUtilsMessengerEXT!(.instance, .messenger, null)
        }

        if .instance != cast(VkInstance, 0)
        {
            .vki.vkDestroyInstance(.instance, null)
        }

        Swag.require(Swag.atomicLoad(ref g_ValidationErrors) == .errors, "the Vulkan validation layer reported errors")
    }

    // Requires that validation reported no error since the context was created.
    mtd requireValid()
    {
        Swag.require(Swag.atomicLoad(ref g_ValidationErrors) == .errors, "the Vulkan validation layer reported errors")
    }

    // Returns the index of a memory type allowed by `typeBits` that has every `flags` bit.
    mtd findMemoryType(typeBits: u32, flags: VkMemoryPropertyFlags)->u32
    {
        var memory: VkPhysicalDeviceMemoryProperties
        .vki.vkGetPhysicalDeviceMemoryProperties(.physical, ref memory)
        for index in memory.memoryTypeCount
        {
            if typeBits & (1_u32 << index) and (memory.memoryTypes[index].propertyFlags & flags) == flags
            {
                return index
            }
        }

        Swag.require(false, "no memory type matches")
        return 0
    }
}

// Creates an instance under the validation layer, picks the first Vulkan 1.3 device, and
// creates a device with one graphics and compute queue.
func createTestContext()->TestContext
{
    var result: #returntype
    result.errors = Swag.atomicLoad(ref g_ValidationErrors)
    result.loader = expect Vulkan.Loader.load()
    Swag.require(result.loader.instanceVersion() >= VK_API_VERSION_1_3, "the Vulkan loader is older than 1.3")

    // The validation layer must be installed: tests fail on its errors instead of skipping it.
    let globalTable   = result.loader.globalTable
    let layers        = expect Vulkan.enumerate!{VkLayerProperties}(func|globalTable|(count: *u32, items: maybe [*] VkLayerProperties)->VkResult => globalTable.vkEnumerateInstanceLayerProperties(count, items))
    var hasValidation = false
    for layer in layers where Vulkan.toString(layer.layerName) == ValidationLayerName
    {
        hasValidation = true
    }

    Swag.require(hasValidation, "the Khronos validation layer is not installed (vulkan-validationlayers)")

    with var messengerInfo: VkDebugUtilsMessengerCreateInfoEXT
    {
        .messageSeverity = .VK_DEBUG_UTILS_MESSAGE_SEVERITY_WARNING_BIT_EXT | .VK_DEBUG_UTILS_MESSAGE_SEVERITY_ERROR_BIT_EXT
        .messageType     = .VK_DEBUG_UTILS_MESSAGE_TYPE_GENERAL_BIT_EXT | .VK_DEBUG_UTILS_MESSAGE_TYPE_VALIDATION_BIT_EXT
        .pfnUserCallback = ref onDebugMessage
    }

    with var application: VkApplicationInfo
    {
        .pApplicationName = "swag vulkan tests".buffer
        .apiVersion       = VK_API_VERSION_1_3
    }

    let layerNames:        [1] maybe [*] const u8 = [ValidationLayerName.buffer]
    let extensionNames:    [1] maybe [*] const u8 = [VK_EXT_DEBUG_UTILS_EXTENSION_NAME.buffer]
    with var instanceInfo: VkInstanceCreateInfo
    {
        .pNext = ref messengerInfo
        .pApplicationInfo        = ref application
        .enabledLayerCount       = 1
        .ppEnabledLayerNames     = layerNames.buffer
        .enabledExtensionCount   = 1
        .ppEnabledExtensionNames = extensionNames.buffer
    }

    expect Vulkan.check(globalTable.vkCreateInstance(ref instanceInfo, null, ref result.instance), "vkCreateInstance")
    result.vki = expect result.loader.loadInstance(result.instance)
    expect Vulkan.check(result.vki.vkCreateDebugUtilsMessengerEXT!(result.instance, ref messengerInfo, null, ref result.messenger))

    // Pick the first device that supports Vulkan 1.3 and has a graphics and compute queue.
    let vki     = ref result.vki
    let devices = expect Vulkan.enumerate!{VkPhysicalDevice}(func|enumerateDevices = vki.vkEnumeratePhysicalDevices, instance = result.instance|(count: *u32, items: maybe [*] VkPhysicalDevice)->VkResult => enumerateDevices(instance, count, items))
    for physical in devices
    {
        var properties: VkPhysicalDeviceProperties
        vki.vkGetPhysicalDeviceProperties(physical, ref properties)
        if properties.apiVersion < VK_API_VERSION_1_3
        {
            continue
        }

        var familyCount: u32
        vki.vkGetPhysicalDeviceQueueFamilyProperties(physical, ref familyCount, null)
        var families: Array!{VkQueueFamilyProperties}
        families.resize(familyCount)
        vki.vkGetPhysicalDeviceQueueFamilyProperties(physical, ref familyCount, families.buffer)
        let wanted = VkQueueFlagBits.VK_QUEUE_GRAPHICS_BIT | .VK_QUEUE_COMPUTE_BIT
        for family, index in families where (family.queueFlags & wanted) == wanted
        {
            result.physical    = physical
            result.queueFamily = cast(u32, index)
            break
        }

        if result.physical != cast(VkPhysicalDevice, 0)
        {
            break
        }
    }

    Swag.require(result.physical != cast(VkPhysicalDevice, 0), "no Vulkan 1.3 device with a graphics and compute queue")

    // Create the device with the Vulkan 1.3 features the engine relies on.
    var features13: VkPhysicalDeviceVulkan13Features
    features13.dynamicRendering = VK_TRUE
    features13.synchronization2 = VK_TRUE
    var priority = 1.0_f32
    with var queueInfo: VkDeviceQueueCreateInfo
    {
        .queueFamilyIndex = result.queueFamily
        .queueCount       = 1
        .pQueuePriorities = ref priority
    }

    with var deviceInfo: VkDeviceCreateInfo
    {
        .pNext = ref features13
        .queueCreateInfoCount = 1
        .pQueueCreateInfos    = ref queueInfo
    }

    expect Vulkan.check(vki.vkCreateDevice(result.physical, ref deviceInfo, null, ref result.device), "vkCreateDevice")
    result.vkd = expect result.loader.loadDevice(result.instance, result.device)
    result.vkd.vkGetDeviceQueue(result.device, result.queueFamily, 0, ref result.queue)
    return result
}

// Reads the SPIR-V words of the compiled fixture `fileName`.
func loadFixtureWords(fileName: string)->Array!{u32}
{
    return expect Vulkan.Shader.wordsFromBytes(expect File.readAllBytes(testFixturePath(fileName)).toSlice())
}

// Returns an empty directory for the test `name` under the temporary directory.
func emptyTestDirectory(name: string)->String
{
    let root   = Path.combine(Env.getSpecialDirectory(Env.SpecialDirectory.Temp).toString(), "swag-shader-tests")
    let folder = Path.combine(root, Format.toString("%-%", name, Env.Process.currentProcessId()))
    if Directory.exists(folder)
    {
        expect Directory.delete(folder, recurse: true)
    }

    expect Directory.create(folder, recurse: true)
    return folder
}
