#include <vulkan/vulkan.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define G1_VK_CHECK(expr) do { VkResult g1_vk_res=(expr); if (g1_vk_res!=VK_SUCCESS) { \
    fprintf(stderr, "G1_VULKAN_FAIL %s: %d\n", #expr, (int)g1_vk_res); return 0; } } while (0)

static int has_extension(const VkExtensionProperties *props, uint32_t count, const char *name) {
    for (uint32_t i=0;i<count;i++) if (!strcmp(props[i].extensionName,name)) return 1;
    return 0;
}

static uint32_t find_memory_type(const VkPhysicalDeviceMemoryProperties *mp, uint32_t mask, VkMemoryPropertyFlags want) {
    for (uint32_t i=0;i<mp->memoryTypeCount;i++)
        if ((mask & (1u<<i)) && (mp->memoryTypes[i].propertyFlags & want)==want) return i;
    return UINT32_MAX;
}

static void image_barrier(VkCommandBuffer cmd, VkImage image, VkImageAspectFlags aspect,
                          VkImageLayout old_layout, VkImageLayout new_layout,
                          VkAccessFlags src_access, VkAccessFlags dst_access) {
    VkImageMemoryBarrier b = {
        .sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
        .srcAccessMask = src_access, .dstAccessMask = dst_access,
        .oldLayout = old_layout, .newLayout = new_layout,
        .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        .image = image,
        .subresourceRange = {aspect, 0, 1, 0, 1},
    };
    vkCmdPipelineBarrier(cmd, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT,
                         0, 0, NULL, 0, NULL, 1, &b);
}

static int probe_device(VkPhysicalDevice pd, uint32_t index) {
    VkPhysicalDeviceProperties props;
    vkGetPhysicalDeviceProperties(pd, &props);

    uint32_t ext_count = 0;
    vkEnumerateDeviceExtensionProperties(pd, NULL, &ext_count, NULL);
    VkExtensionProperties *exts = calloc(ext_count ? ext_count : 1, sizeof *exts);
    if (!exts) return 0;
    if (vkEnumerateDeviceExtensionProperties(pd, NULL, &ext_count, exts) != VK_SUCCESS) {
        free(exts); return 0;
    }
    int has_portability = has_extension(exts, ext_count, "VK_KHR_portability_subset");
    int has_memory_fd = has_extension(exts, ext_count, "VK_KHR_external_memory_fd");
    int has_memory_metal = has_extension(exts, ext_count, "VK_EXT_external_memory_metal");
    int has_semaphore_fd = has_extension(exts, ext_count, "VK_KHR_external_semaphore_fd");
    int has_fence_fd = has_extension(exts, ext_count, "VK_KHR_external_fence_fd");
    free(exts);

    uint32_t family_count = 0;
    vkGetPhysicalDeviceQueueFamilyProperties(pd, &family_count, NULL);
    VkQueueFamilyProperties *families = calloc(family_count ? family_count : 1, sizeof *families);
    if (!families) return 0;
    vkGetPhysicalDeviceQueueFamilyProperties(pd, &family_count, families);
    uint32_t family = UINT32_MAX;
    for (uint32_t i=0;i<family_count;i++) {
        if (families[i].queueCount && (families[i].queueFlags & (VK_QUEUE_GRAPHICS_BIT|VK_QUEUE_COMPUTE_BIT))) {
            family = i; break;
        }
    }
    free(families);

    printf("G1_VULKAN_DEVICE index=%u name=%s type=%u api=%u.%u.%u vendor=0x%x device=0x%x queue=%u ext=%u memory_fd=%s memory_metal=%s semaphore_fd=%s fence_fd=%s\n",
           index, props.deviceName, props.deviceType,
           VK_VERSION_MAJOR(props.apiVersion), VK_VERSION_MINOR(props.apiVersion), VK_VERSION_PATCH(props.apiVersion),
           props.vendorID, props.deviceID, family, ext_count,
           has_memory_fd?"yes":"no", has_memory_metal?"yes":"no",
           has_semaphore_fd?"yes":"no", has_fence_fd?"yes":"no");
    if (family == UINT32_MAX) { printf("G1_VULKAN_DEVICE_FAIL index=%u no_queue\n", index); return 0; }

    float prio = 1.0f;
    VkDeviceQueueCreateInfo qci = {
        .sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
        .queueFamilyIndex = family, .queueCount = 1, .pQueuePriorities = &prio,
    };
    const char *dev_exts[1] = { "VK_KHR_portability_subset" };
    VkDeviceCreateInfo dci = {
        .sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
        .queueCreateInfoCount = 1, .pQueueCreateInfos = &qci,
        .enabledExtensionCount = has_portability ? 1u : 0u,
        .ppEnabledExtensionNames = dev_exts,
    };
    VkDevice dev = VK_NULL_HANDLE;
    VkResult r = vkCreateDevice(pd, &dci, NULL, &dev);
    if (r != VK_SUCCESS) {
        printf("G1_VULKAN_DEVICE_FAIL index=%u create_device=%d\n", index, (int)r);
        return 0;
    }

    VkPhysicalDeviceMemoryProperties mp;
    vkGetPhysicalDeviceMemoryProperties(pd, &mp);
    VkQueue queue = VK_NULL_HANDLE;
    vkGetDeviceQueue(dev, family, 0, &queue);

    const uint32_t W = 64, H = 64;
    const VkFormat format = VK_FORMAT_R8G8B8A8_UNORM;
    VkFormatProperties fp;
    vkGetPhysicalDeviceFormatProperties(pd, format, &fp);
    if (!(fp.optimalTilingFeatures & VK_FORMAT_FEATURE_TRANSFER_DST_BIT) ||
        !(fp.optimalTilingFeatures & VK_FORMAT_FEATURE_TRANSFER_SRC_BIT)) {
        printf("G1_VULKAN_DEVICE_FAIL index=%u format_features=0x%x\n", index, fp.optimalTilingFeatures);
        vkDestroyDevice(dev, NULL);
        return 0;
    }

    VkImageCreateInfo ici = {
        .sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
        .imageType = VK_IMAGE_TYPE_2D, .format = format,
        .extent = { W, H, 1 }, .mipLevels = 1, .arrayLayers = 1,
        .samples = VK_SAMPLE_COUNT_1_BIT, .tiling = VK_IMAGE_TILING_OPTIMAL,
        .usage = VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT,
        .sharingMode = VK_SHARING_MODE_EXCLUSIVE,
        .initialLayout = VK_IMAGE_LAYOUT_UNDEFINED,
    };
    VkImage image = VK_NULL_HANDLE;
    G1_VK_CHECK(vkCreateImage(dev, &ici, NULL, &image));
    VkMemoryRequirements image_req;
    vkGetImageMemoryRequirements(dev, image, &image_req);
    uint32_t image_type = find_memory_type(&mp, image_req.memoryTypeBits, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
    if (image_type == UINT32_MAX) image_type = find_memory_type(&mp, image_req.memoryTypeBits, 0);
    if (image_type == UINT32_MAX) { printf("G1_VULKAN_DEVICE_FAIL index=%u image_memory\n", index); vkDestroyImage(dev,image,NULL); vkDestroyDevice(dev,NULL); return 0; }
    VkMemoryAllocateInfo iai = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
        .allocationSize = image_req.size, .memoryTypeIndex = image_type,
    };
    VkDeviceMemory image_mem = VK_NULL_HANDLE;
    G1_VK_CHECK(vkAllocateMemory(dev, &iai, NULL, &image_mem));
    G1_VK_CHECK(vkBindImageMemory(dev, image, image_mem, 0));

    const VkDeviceSize bytes = (VkDeviceSize)W * H * 4;
    VkBufferCreateInfo bci = {
        .sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
        .size = bytes, .usage = VK_BUFFER_USAGE_TRANSFER_DST_BIT,
        .sharingMode = VK_SHARING_MODE_EXCLUSIVE,
    };
    VkBuffer buffer = VK_NULL_HANDLE;
    G1_VK_CHECK(vkCreateBuffer(dev, &bci, NULL, &buffer));
    VkMemoryRequirements buffer_req;
    vkGetBufferMemoryRequirements(dev, buffer, &buffer_req);
    uint32_t buffer_type = find_memory_type(&mp, buffer_req.memoryTypeBits,
                                            VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
    if (buffer_type == UINT32_MAX) buffer_type = find_memory_type(&mp, buffer_req.memoryTypeBits, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT);
    if (buffer_type == UINT32_MAX) { printf("G1_VULKAN_DEVICE_FAIL index=%u buffer_memory\n", index); vkDestroyBuffer(dev,buffer,NULL); vkDestroyImage(dev,image,NULL); vkFreeMemory(dev,image_mem,NULL); vkDestroyDevice(dev,NULL); return 0; }
    VkMemoryAllocateInfo bai = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
        .allocationSize = buffer_req.size, .memoryTypeIndex = buffer_type,
    };
    VkDeviceMemory buffer_mem = VK_NULL_HANDLE;
    G1_VK_CHECK(vkAllocateMemory(dev, &bai, NULL, &buffer_mem));
    G1_VK_CHECK(vkBindBufferMemory(dev, buffer, buffer_mem, 0));

    VkCommandPoolCreateInfo cpci = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
        .flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT,
        .queueFamilyIndex = family,
    };
    VkCommandPool pool = VK_NULL_HANDLE;
    G1_VK_CHECK(vkCreateCommandPool(dev, &cpci, NULL, &pool));
    VkCommandBufferAllocateInfo cbai = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
        .commandPool = pool, .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY, .commandBufferCount = 1,
    };
    VkCommandBuffer cmd = VK_NULL_HANDLE;
    G1_VK_CHECK(vkAllocateCommandBuffers(dev, &cbai, &cmd));
    VkCommandBufferBeginInfo cbbi = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
        .flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT,
    };
    G1_VK_CHECK(vkBeginCommandBuffer(cmd, &cbbi));
    image_barrier(cmd, image, VK_IMAGE_ASPECT_COLOR_BIT,
                  VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 0,
                  VK_ACCESS_TRANSFER_WRITE_BIT);
    VkClearColorValue clear = { .float32 = { 0.25f, 0.5f, 0.75f, 1.0f } };
    VkImageSubresourceRange range = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 1 };
    vkCmdClearColorImage(cmd, image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, &clear, 1, &range);
    image_barrier(cmd, image, VK_IMAGE_ASPECT_COLOR_BIT,
                  VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                  VK_ACCESS_TRANSFER_WRITE_BIT, VK_ACCESS_TRANSFER_READ_BIT);
    VkBufferImageCopy copy = {
        .bufferOffset = 0, .bufferRowLength = 0, .bufferImageHeight = 0,
        .imageSubresource = { VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 1 },
        .imageOffset = { 0, 0, 0 }, .imageExtent = { W, H, 1 },
    };
    vkCmdCopyImageToBuffer(cmd, image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, buffer, 1, &copy);
    VkBufferMemoryBarrier bb = {
        .sType = VK_STRUCTURE_TYPE_BUFFER_MEMORY_BARRIER,
        .srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT,
        .dstAccessMask = VK_ACCESS_HOST_READ_BIT,
        .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        .buffer = buffer, .offset = 0, .size = bytes,
    };
    vkCmdPipelineBarrier(cmd, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_HOST_BIT,
                         0, 0, NULL, 1, &bb, 0, NULL);
    G1_VK_CHECK(vkEndCommandBuffer(cmd));

    VkFenceCreateInfo fci = { .sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO };
    VkFence fence = VK_NULL_HANDLE;
    G1_VK_CHECK(vkCreateFence(dev, &fci, NULL, &fence));
    VkSubmitInfo si = {
        .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO,
        .commandBufferCount = 1, .pCommandBuffers = &cmd,
    };
    G1_VK_CHECK(vkQueueSubmit(queue, 1, &si, fence));
    G1_VK_CHECK(vkWaitForFences(dev, 1, &fence, VK_TRUE, 5000000000ULL));
    G1_VK_CHECK(vkResetFences(dev, 1, &fence));

    void *mapped = NULL;
    G1_VK_CHECK(vkMapMemory(dev, buffer_mem, 0, bytes, 0, &mapped));
    const unsigned char *pixels = mapped;
    int ok = 1;
    const int target[4] = { 64, 128, 191, 255 };
    for (uint32_t y=0;y<H && ok;y++)
        for (uint32_t x=0;x<W && ok;x++)
            for (int c=0;c<4;c++) {
                int v = pixels[(y*W+x)*4+c];
                if (abs(v-target[c])>1) { ok=0; break; }
            }
    const unsigned char *px = pixels;
    printf("G1_VULKAN_DEVICE_%s index=%u name=%s pixel=%u,%u,%u,%u internal=%s external_memory_fd=%s external_memory_metal=%s\n",
           ok?"OK":"FAIL", index, props.deviceName, px[0],px[1],px[2],px[3],
           (props.deviceType==VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)?"discrete":"integrated",
           has_memory_fd?"yes":"no", has_memory_metal?"yes":"no");
    vkUnmapMemory(dev, buffer_mem);

    vkDestroyFence(dev, fence, NULL);
    vkDestroyCommandPool(dev, pool, NULL);
    vkDestroyBuffer(dev, buffer, NULL);
    vkFreeMemory(dev, buffer_mem, NULL);
    vkDestroyImage(dev, image, NULL);
    vkFreeMemory(dev, image_mem, NULL);
    vkDestroyDevice(dev, NULL);
    return ok;
}

int main(void) {
    uint32_t version = 0;
    VkResult r = vkEnumerateInstanceVersion(&version);
    printf("G1_VULKAN instance_version=%u.%u.%u\n",
           VK_VERSION_MAJOR(version), VK_VERSION_MINOR(version), VK_VERSION_PATCH(version));

    uint32_t inst_ext_count = 0;
    vkEnumerateInstanceExtensionProperties(NULL, &inst_ext_count, NULL);
    VkExtensionProperties *inst_exts = calloc(inst_ext_count ? inst_ext_count : 1, sizeof *inst_exts);
    if (!inst_exts) return 1;
    vkEnumerateInstanceExtensionProperties(NULL, &inst_ext_count, inst_exts);
    int portability = has_extension(inst_exts, inst_ext_count, "VK_KHR_portability_enumeration");
    free(inst_exts);

    VkApplicationInfo ai = {
        .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
        .pApplicationName = "g1-vulkan", .applicationVersion = 1,
        .pEngineName = "g1", .engineVersion = 1,
        .apiVersion = VK_API_VERSION_1_1,
    };
    const char *enabled[1] = { "VK_KHR_portability_enumeration" };
    VkInstanceCreateInfo ci = {
        .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
        .pApplicationInfo = &ai,
        .enabledExtensionCount = portability ? 1u : 0u,
        .ppEnabledExtensionNames = enabled,
        .flags = portability ? VK_INSTANCE_CREATE_ENUMERATE_PORTABILITY_BIT_KHR : 0,
    };
    VkInstance instance = VK_NULL_HANDLE;
    r = vkCreateInstance(&ci, NULL, &instance);
    if (r != VK_SUCCESS) { printf("G1_VULKAN_FAIL create_instance=%d\n", (int)r); return 1; }

    uint32_t count = 0;
    r = vkEnumeratePhysicalDevices(instance, &count, NULL);
    if (r != VK_SUCCESS) { printf("G1_VULKAN_FAIL enumerate_count=%d\n", (int)r); vkDestroyInstance(instance,NULL); return 1; }
    VkPhysicalDevice *devices = calloc(count ? count : 1, sizeof *devices);
    if (!devices) { vkDestroyInstance(instance,NULL); return 1; }
    if (count && vkEnumeratePhysicalDevices(instance, &count, devices) != VK_SUCCESS) count = 0;
    printf("G1_VULKAN devices=%u portability=%s\n", count, portability?"yes":"no");

    int ok_count = 0;
    for (uint32_t i=0;i<count;i++) if (probe_device(devices[i], i)) ok_count++;
    free(devices);
    vkDestroyInstance(instance, NULL);
    printf("G1_VULKAN_OK devices=%u ok=%d\n", count, ok_count);
    return count && ok_count == (int)count ? 0 : 1;
}
