#global internal

using Core, Vulkan

enum VulkanImagePreparationStage
{
    Images
    Views
    Discard
}

// A streamed image can have separate sRGB, linear and normal-Z textures. The device thread owns
// memory accounting and texture handles. The executor owns the native objects while a job runs.
#[Swag.NoCopy]
public struct VulkanImagePreparation
{
    device:       maybe *VulkanDevice
    work:         Swag.Work
    descs:        [3] TextureDesc
    images:       [3] VulkanImage
    requirements: [3] VkMemoryRequirements
    viewTypes:    [3] VkImageViewType
    error:        Swag.Error     // Preserves the failure type and message across the worker.
    stage:        VulkanImagePreparationStage
    cancelled:    bool
}

impl VulkanImagePreparation
{
    // Lets the active native work finish, then discards its result.
    public mtd cancel()
    {
        .cancelled = true
    }

    // Waits for the worker phase. The device thread still has to advance or collect it.
    public mtd waitForPreparation() => .work.wait()

    public mtd const isPending()->bool => .work.isPending()
    public mtd const needsViews()->bool => .stage == .Views
    public mtd const hasTexture(slot: u64)->bool => .descs[slot].width != 0

    mtd createImages() fail
    {
        let vk = unwrap .device
        for desc, index in .descs where desc.width
        {
            var info     = try vk.textureInfo(desc)
            let families = vk.graphicsComputeFamilies()
            if families[0] != families[1]
            {
                info.info.sharingMode           = .VK_SHARING_MODE_CONCURRENT
                info.info.queueFamilyIndexCount = 2
                info.info.pQueueFamilyIndices   = ref families[0]
            }

            let image = ref .images[index]
            try check(vk.vkd.vkCreateImage(vk.device, ref info.info, null, ref image.image), "vkCreateImage")
            vk.vkd.vkGetImageMemoryRequirements(vk.device, image.image, ref .requirements[index])
            image.describe(info.info, info.aspect)
            image.sharedRead  = vk.queues.count > 1
            .viewTypes[index] = info.viewType
        }
    }

    mtd createViews() fail
    {
        let vk = unwrap .device
        for ref image, index in .images where image.image != cast(VkImage, 0)
        {
            try check(vk.vkd.vkBindImageMemory(vk.device, image.image, image.allocation.memory, image.allocation.offset), "vkBindImageMemory")
            image.view = try vk.createView(deref image, .viewTypes[index], 0, image.levels, 0, image.faces)
        }
    }

    mtd destroyObjects()
    {
        let vk = unwrap .device
        for ref image in .images
        {
            vk.vkd.vkDestroyImageView(vk.device, image.view, null)
            vk.vkd.vkDestroyImage(vk.device, image.image, null)
        }
    }
}

#[Swag.NoCopy]
struct VulkanImageRetirement
{
    work:    Swag.Work
    garbage: VulkanGarbage
}

impl VulkanDevice
{
    const PendingImageLimit = 48

    public mtd prepareStreamedImage(descs: [3] TextureDesc)->maybe *VulkanImagePreparation
        where ends .imagePreparations
    {
        if .imagePreparations.count >= PendingImageLimit
        {
            return null
        }

        let job = Memory.new!{VulkanImagePreparation}()
        job.device = me
        job.descs  = descs
        .imagePreparations.add(job)
        job.work.submit(func|job|()
        {
            catch job.createImages() as error
            {
                job.error.capture(error)
            }
        },
                        .Normal,
                        ref .imageExecutor)
        return job
    }

    // Reports whether the driver refused memory, which may be free again at a later frame.
    private func isOutOfMemory(error: any)->bool
    {
        if error is ResultError as native
        {
            return native.result == .VK_ERROR_OUT_OF_HOST_MEMORY or native.result == .VK_ERROR_OUT_OF_DEVICE_MEMORY
        }

        return false
    }

    // Polls without waiting. Allocation belongs to the device thread so all prepared images,
    // resident images and objects pending retirement share the same memory ceiling. A driver that
    // has no memory left counts as that ceiling: the caller keeps what is resident and retries.
    public mtd advanceStreamedImage(job: *VulkanImagePreparation)->bool fail
        where .imageExecutor keeps job
    {
        if job.work.isPending()
        {
            return false
        }

        if not job.error.isEmpty()
        {
            if isOutOfMemory(unwrap job.error.value())
            {
                fail GpuMemoryBudgetError{"the Vulkan driver has no memory for a streamed image"}
            }

            try job.error.raise()
        }

        if job.stage == .Views
        {
            return true
        }

        for ref image, index in job.images where image.image != cast(VkImage, 0)
        {
            image.allocation = catch .memory.allocate(job.requirements[index], .Device, false) as error
            {
                if isOutOfMemory(error)
                {
                    fail GpuMemoryBudgetError{"the Vulkan driver has no memory for a streamed image"}
                }

                fail error
            }
        }

        job.stage = .Views
        job.work.submit(func|job|()
        {
            catch job.createViews() as error
            {
                job.error.capture(error)
            }
        },
                        .Normal,
                        ref .imageExecutor)
        return false
    }

    // Transfers a prepared image from `job` to a device texture. If allocating its handle fails,
    // the job still owns the image.
    public mtd takeStreamedTexture(job: *VulkanImagePreparation, index: u32)->TextureHandle fail
        where ends .textures
    {
        Swag.assert(job.stage == .Views and not job.work.isPending())
        let result = try .addTexture(ref job.images[index], job.descs[index], prepared: true)
        job.images[index] = {}
        return result
    }

    mtd collectImagePreparations(all: bool)
        where ends .imagePreparations
    {
        var kept = 0_u64
        for entry in .imagePreparations
        {
            let job = unwrap entry
            if all
            {
                job.work.wait()
                if job.stage != .Discard
                {
                    job.destroyObjects()
                }
            }
            else if not job.cancelled or job.work.isPending()
            {
                .imagePreparations[kept] = job
                kept += 1
                continue
            }
            else if job.stage != .Discard and
                    (job.images[0].image != cast(VkImage, 0) or
                     job.images[1].image != cast(VkImage, 0) or
                     job.images[2].image != cast(VkImage, 0))
            {
                job.stage = .Discard
                job.work.submit(func|job|() { job.destroyObjects() }, .Normal, ref .imageExecutor)
                .imagePreparations[kept] = job
                kept += 1
                continue
            }

            for ref image in job.images
            {
                .memory.free(image.allocation)
            }

            Memory.delete(job)
        }

        .imagePreparations.resize(kept)
    }

    mtd retireStreamedImage(garbage: *VulkanGarbage)
    {
        let job = Memory.new!{VulkanImageRetirement}()
        swap(ref job.garbage, garbage)
        .imageRetirements.add(job)
        let device = me
        job.work.submit(func|device, job|() { device.destroyGarbageObjects(ref job.garbage) }, .Normal, ref .imageExecutor)
    }

    mtd collectImageRetirements(all: bool)
    {
        var kept = 0_u64
        for entry in .imageRetirements
        {
            let job = unwrap entry
            if all
            {
                job.work.wait()
            }
            else if job.work.isPending()
            {
                .imageRetirements[kept] = job
                kept += 1
                continue
            }

            .reclaimGarbage(ref job.garbage)
            Memory.delete(job)
        }

        .imageRetirements.resize(kept)
    }
}
