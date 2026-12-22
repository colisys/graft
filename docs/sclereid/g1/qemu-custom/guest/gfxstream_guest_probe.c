#include <vulkan/vulkan.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <stdint.h>
#include <time.h>

static void fail(const char *what, VkResult r) {
    fprintf(stderr, "GFXSTREAM_FAIL %s r=%d\n", what, (int)r);
    exit(10);
}

int main(int argc, char **argv) {
    int iters = argc > 1 ? atoi(argv[1]) : 1;
    if (iters < 1) iters = 1;
    uint32_t ver = 0;
    VkResult r = vkEnumerateInstanceVersion(&ver);
    printf("GFXSTREAM_GUEST instver r=%d ver=%u.%u.%u\n", r,
           VK_VERSION_MAJOR(ver), VK_VERSION_MINOR(ver), VK_VERSION_PATCH(ver));

    VkApplicationInfo ai = {
        .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
        .pApplicationName = "graft-gfxstream-guest-probe",
        .applicationVersion = 1,
        .apiVersion = VK_API_VERSION_1_1,
    };
    VkInstanceCreateInfo ici = {
        .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
        .pApplicationInfo = &ai,
    };
    VkInstance inst = VK_NULL_HANDLE;
    r = vkCreateInstance(&ici, NULL, &inst);
    printf("GFXSTREAM_GUEST createInstance r=%d inst=%p\n", r, (void *)inst);
    if (r != VK_SUCCESS) fail("createInstance", r);

    uint32_t n = 0;
    r = vkEnumeratePhysicalDevices(inst, &n, NULL);
    printf("GFXSTREAM_GUEST enumDevices r=%d n=%u\n", r, n);
    if (r != VK_SUCCESS || n == 0) fail("enumDevices", r != VK_SUCCESS ? r : VK_ERROR_INITIALIZATION_FAILED);
    VkPhysicalDevice pd = VK_NULL_HANDLE;
    r = vkEnumeratePhysicalDevices(inst, &n, &pd);
    if (r != VK_SUCCESS) fail("enumDevices2", r);
    VkPhysicalDeviceProperties props;
    vkGetPhysicalDeviceProperties(pd, &props);
    printf("GFXSTREAM_GUEST device name=%s api=%u.%u.%u vendor=0x%x device=0x%x type=%u\n",
           props.deviceName,
           VK_VERSION_MAJOR(props.apiVersion), VK_VERSION_MINOR(props.apiVersion),
           VK_VERSION_PATCH(props.apiVersion), props.vendorID, props.deviceID,
           props.deviceType);

    uint32_t qn = 0;
    vkGetPhysicalDeviceQueueFamilyProperties(pd, &qn, NULL);
    if (qn == 0) { fprintf(stderr, "GFXSTREAM_FAIL no queue family\n"); return 4; }
    VkQueueFamilyProperties *qp = calloc(qn, sizeof(*qp));
    vkGetPhysicalDeviceQueueFamilyProperties(pd, &qn, qp);
    uint32_t qf = UINT32_MAX;
    for (uint32_t i = 0; i < qn; i++) {
        if ((qp[i].queueFlags & VK_QUEUE_GRAPHICS_BIT) &&
            (qp[i].queueFlags & VK_QUEUE_TRANSFER_BIT)) { qf = i; break; }
    }
    if (qf == UINT32_MAX) {
        for (uint32_t i = 0; i < qn; i++) {
            if (qp[i].queueFlags & VK_QUEUE_GRAPHICS_BIT) { qf = i; break; }
        }
    }
    free(qp);
    if (qf == UINT32_MAX) { fprintf(stderr, "GFXSTREAM_FAIL no graphics queue\n"); return 4; }

    float prio = 1.0f;
    VkDeviceQueueCreateInfo qci = {
        .sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
        .queueFamilyIndex = qf,
        .queueCount = 1,
        .pQueuePriorities = &prio,
    };
    VkDeviceCreateInfo dci = {
        .sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
        .queueCreateInfoCount = 1,
        .pQueueCreateInfos = &qci,
    };
    VkDevice dev = VK_NULL_HANDLE;
    r = vkCreateDevice(pd, &dci, NULL, &dev);
    printf("GFXSTREAM_GUEST createDevice r=%d dev=%p qf=%u\n", r, (void *)dev, qf);
    if (r != VK_SUCCESS) fail("createDevice", r);
    VkQueue q = VK_NULL_HANDLE;
    vkGetDeviceQueue(dev, qf, 0, &q);

    const uint32_t W = 64, H = 64;
    VkImageCreateInfo imgci = {
        .sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
        .imageType = VK_IMAGE_TYPE_2D,
        .format = VK_FORMAT_R8G8B8A8_UNORM,
        .extent = { W, H, 1 },
        .mipLevels = 1,
        .arrayLayers = 1,
        .samples = VK_SAMPLE_COUNT_1_BIT,
        .tiling = VK_IMAGE_TILING_OPTIMAL,
        .usage = VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT |
                 VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT,
        .sharingMode = VK_SHARING_MODE_EXCLUSIVE,
        .initialLayout = VK_IMAGE_LAYOUT_UNDEFINED,
    };
    VkImage img = VK_NULL_HANDLE;
    r = vkCreateImage(dev, &imgci, NULL, &img);
    printf("GFXSTREAM_GUEST createImage r=%d\n", r);
    if (r != VK_SUCCESS) fail("createImage", r);

    VkMemoryRequirements imgr;
    vkGetImageMemoryRequirements(dev, img, &imgr);
    VkPhysicalDeviceMemoryProperties mp;
    vkGetPhysicalDeviceMemoryProperties(pd, &mp);
    uint32_t imi = UINT32_MAX;
    for (uint32_t i = 0; i < mp.memoryTypeCount; i++) {
        if ((imgr.memoryTypeBits & (1u << i)) &&
            (mp.memoryTypes[i].propertyFlags & VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT)) {
            imi = i; break;
        }
    }
    if (imi == UINT32_MAX) {
        for (uint32_t i = 0; i < mp.memoryTypeCount; i++) {
            if (imgr.memoryTypeBits & (1u << i)) { imi = i; break; }
        }
    }
    if (imi == UINT32_MAX) { fprintf(stderr, "GFXSTREAM_FAIL no image memory type\n"); return 5; }
    VkMemoryAllocateInfo imai = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
        .allocationSize = imgr.size,
        .memoryTypeIndex = imi,
    };
    VkDeviceMemory imem = VK_NULL_HANDLE;
    r = vkAllocateMemory(dev, &imai, NULL, &imem);
    printf("GFXSTREAM_GUEST allocateImageMemory r=%d type=%u size=%llu\n", r, imi,
           (unsigned long long)imgr.size);
    if (r != VK_SUCCESS) fail("allocateImageMemory", r);
    r = vkBindImageMemory(dev, img, imem, 0);
    printf("GFXSTREAM_GUEST bindImageMemory r=%d\n", r);
    if (r != VK_SUCCESS) fail("bindImageMemory", r);

    VkBufferCreateInfo bci = {
        .sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
        .size = W * H * 4,
        .usage = VK_BUFFER_USAGE_TRANSFER_SRC_BIT | VK_BUFFER_USAGE_TRANSFER_DST_BIT,
        .sharingMode = VK_SHARING_MODE_EXCLUSIVE,
    };
    VkBuffer buf = VK_NULL_HANDLE;
    r = vkCreateBuffer(dev, &bci, NULL, &buf);
    printf("GFXSTREAM_GUEST createBuffer r=%d\n", r);
    if (r != VK_SUCCESS) fail("createBuffer", r);
    VkMemoryRequirements br;
    vkGetBufferMemoryRequirements(dev, buf, &br);
    uint32_t bmi = UINT32_MAX;
    for (uint32_t i = 0; i < mp.memoryTypeCount; i++) {
        if ((br.memoryTypeBits & (1u << i)) &&
            (mp.memoryTypes[i].propertyFlags &
             (VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT)) ==
             (VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT)) {
            bmi = i; break;
        }
    }
    if (bmi == UINT32_MAX) { fprintf(stderr, "GFXSTREAM_FAIL no host-visible memory type\n"); return 6; }
    VkMemoryAllocateInfo bmai = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
        .allocationSize = br.size,
        .memoryTypeIndex = bmi,
    };
    VkDeviceMemory bmem = VK_NULL_HANDLE;
    r = vkAllocateMemory(dev, &bmai, NULL, &bmem);
    printf("GFXSTREAM_GUEST allocateBufferMemory r=%d type=%u size=%llu\n", r, bmi,
           (unsigned long long)br.size);
    if (r != VK_SUCCESS) fail("allocateBufferMemory", r);
    r = vkBindBufferMemory(dev, buf, bmem, 0);
    if (r != VK_SUCCESS) fail("bindBufferMemory", r);
    void *ptr = NULL;
    r = vkMapMemory(dev, bmem, 0, VK_WHOLE_SIZE, 0, &ptr);
    if (r != VK_SUCCESS) fail("mapMemory", r);
    memset(ptr, 0, W * H * 4);

    VkCommandPoolCreateInfo pci = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
        .queueFamilyIndex = qf,
        .flags = VK_COMMAND_POOL_CREATE_RESET_COMMAND_BUFFER_BIT,
    };
    VkCommandPool pool = VK_NULL_HANDLE;
    r = vkCreateCommandPool(dev, &pci, NULL, &pool);
    if (r != VK_SUCCESS) fail("createCommandPool", r);
    VkCommandBufferAllocateInfo cbai = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
        .commandPool = pool,
        .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY,
        .commandBufferCount = 1,
    };
    VkCommandBuffer cmd = VK_NULL_HANDLE;
    r = vkAllocateCommandBuffers(dev, &cbai, &cmd);
    if (r != VK_SUCCESS) fail("allocateCommandBuffers", r);
    VkCommandBufferBeginInfo cbbi = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
        .flags = iters == 1 ? VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT : 0,
    };
    r = vkBeginCommandBuffer(cmd, &cbbi);
    if (r != VK_SUCCESS) fail("beginCommandBuffer", r);

    VkImageSubresourceRange range = {
        .aspectMask = VK_IMAGE_ASPECT_COLOR_BIT,
        .baseMipLevel = 0, .levelCount = 1,
        .baseArrayLayer = 0, .layerCount = 1,
    };
    VkImageMemoryBarrier to_dst = {
        .sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
        .srcAccessMask = 0,
        .dstAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT,
        .oldLayout = VK_IMAGE_LAYOUT_UNDEFINED,
        .newLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
        .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        .image = img,
        .subresourceRange = range,
    };
    vkCmdPipelineBarrier(cmd, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT,
                         VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 0, NULL, 0, NULL, 1, &to_dst);
    VkClearColorValue clear = { { 0.25f, 0.5f, 0.75f, 1.0f } };
    vkCmdClearColorImage(cmd, img, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                         &clear, 1, &range);
    VkImageMemoryBarrier to_src = {
        .sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
        .srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT,
        .dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT,
        .oldLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
        .newLayout = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
        .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        .image = img,
        .subresourceRange = range,
    };
    vkCmdPipelineBarrier(cmd, VK_PIPELINE_STAGE_TRANSFER_BIT,
                         VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 0, NULL, 0, NULL, 1, &to_src);
    VkBufferImageCopy copy = {
        .bufferOffset = 0,
        .bufferRowLength = 0,
        .bufferImageHeight = 0,
        .imageSubresource = {
            .aspectMask = VK_IMAGE_ASPECT_COLOR_BIT,
            .mipLevel = 0,
            .baseArrayLayer = 0,
            .layerCount = 1,
        },
        .imageOffset = { 0, 0, 0 },
        .imageExtent = { W, H, 1 },
    };
    vkCmdCopyImageToBuffer(cmd, img, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
                           buf, 1, &copy);
    VkImageMemoryBarrier to_host = {
        .sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
        .srcAccessMask = VK_ACCESS_TRANSFER_READ_BIT,
        .dstAccessMask = VK_ACCESS_HOST_READ_BIT,
        .oldLayout = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL,
        .newLayout = VK_IMAGE_LAYOUT_GENERAL,
        .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
        .image = img,
        .subresourceRange = range,
    };
    vkCmdPipelineBarrier(cmd, VK_PIPELINE_STAGE_TRANSFER_BIT,
                         VK_PIPELINE_STAGE_HOST_BIT, 0, 0, NULL, 0, NULL, 1, &to_host);
    r = vkEndCommandBuffer(cmd);
    if (r != VK_SUCCESS) fail("endCommandBuffer", r);

    VkFenceCreateInfo fci = { .sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO };
    VkFence fence = VK_NULL_HANDLE;
    r = vkCreateFence(dev, &fci, NULL, &fence);
    if (r != VK_SUCCESS) fail("createFence", r);
    VkSubmitInfo si = {
        .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO,
        .commandBufferCount = 1,
        .pCommandBuffers = &cmd,
    };
    struct timespec t0, t1;
    clock_gettime(CLOCK_MONOTONIC, &t0);
    for (int i = 0; i < iters; i++) {
        r = vkQueueSubmit(q, 1, &si, fence);
        if (r != VK_SUCCESS) fail("queueSubmit", r);
        r = vkWaitForFences(dev, 1, &fence, VK_TRUE, 5000000000ULL);
        if (r != VK_SUCCESS) fail("waitFence", r);
        if (i + 1 < iters) {
            r = vkResetFences(dev, 1, &fence);
            if (r != VK_SUCCESS) fail("resetFence", r);
        }
    }
    clock_gettime(CLOCK_MONOTONIC, &t1);
    double elapsed = (t1.tv_sec - t0.tv_sec) + (t1.tv_nsec - t0.tv_nsec) / 1e9;
    printf("GFXSTREAM_GUEST queueSubmit r=0\n");
    printf("GFXSTREAM_GUEST waitFence r=0\n");
    if (iters > 1) {
        printf("GFXSTREAM_GUEST_BENCH iters=%d seconds=%.6f ms_per_iter=%.3f iter_per_s=%.1f\n",
               iters, elapsed, elapsed * 1000.0 / iters, iters / elapsed);
    }
    r = vkQueueWaitIdle(q);
    if (r != VK_SUCCESS) fail("queueWaitIdle", r);

    const uint8_t *px = (const uint8_t *)ptr;
    printf("GFXSTREAM_GUEST pixel0=%u,%u,%u,%u pixel1=%u,%u,%u,%u\n",
           px[0], px[1], px[2], px[3], px[4], px[5], px[6], px[7]);
    int ok = px[0] >= 63 && px[0] <= 65 && px[1] >= 127 && px[1] <= 129 &&
             px[2] >= 190 && px[2] <= 192 && px[3] == 255;
    int ok2 = px[4] >= 63 && px[4] <= 65 && px[5] >= 127 && px[5] <= 129 &&
              px[6] >= 190 && px[6] <= 192 && px[7] == 255;
    int changed = 0;
    for (uint32_t i = 0; i < W * H * 4; i++) {
        if (px[i] != px[i % 4]) { changed++; }
    }
    printf("GFXSTREAM_GUEST pixels_ok=%d,%d nonzero=%d\n", ok, ok2, changed);

    vkUnmapMemory(dev, bmem);
    vkDestroyFence(dev, fence, NULL);
    vkDestroyCommandPool(dev, pool, NULL);
    vkDestroyBuffer(dev, buf, NULL);
    vkFreeMemory(dev, bmem, NULL);
    vkDestroyImage(dev, img, NULL);
    vkFreeMemory(dev, imem, NULL);
    vkDestroyDevice(dev, NULL);
    vkDestroyInstance(inst, NULL);
    if (!ok || !ok2) {
        fprintf(stderr, "GFXSTREAM_FAIL readback mismatch\n");
        return 11;
    }
    printf("GFXSTREAM_GUEST_PROBE_OK\n");
    return 0;
}
