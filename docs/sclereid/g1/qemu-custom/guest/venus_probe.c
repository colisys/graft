#include <vulkan/vulkan.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>
#include <time.h>

static void die(const char *what, VkResult r) {
    fprintf(stderr, "FAIL %s r=%d\n", what, r);
    exit(10);
}

int main(int argc, char **argv) {
    int iters = argc > 1 ? atoi(argv[1]) : 1;
    if (iters < 1) iters = 1;
    uint32_t ver = 0;
    VkResult r = vkEnumerateInstanceVersion(&ver);
    printf("VENUS instver r=%d ver=%u.%u.%u\n", r,
           VK_VERSION_MAJOR(ver), VK_VERSION_MINOR(ver), VK_VERSION_PATCH(ver));

    VkApplicationInfo ai = {
        .sType = VK_STRUCTURE_TYPE_APPLICATION_INFO,
        .pApplicationName = "graft-venus-probe",
        .applicationVersion = 1,
        .apiVersion = VK_API_VERSION_1_1,
    };
    VkInstanceCreateInfo ici = {
        .sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO,
        .pApplicationInfo = &ai,
    };
    VkInstance inst = VK_NULL_HANDLE;
    r = vkCreateInstance(&ici, NULL, &inst);
    printf("VENUS createInstance r=%d inst=%p\n", r, (void *)inst);
    if (r != VK_SUCCESS) return 2;

    uint32_t n = 0;
    r = vkEnumeratePhysicalDevices(inst, &n, NULL);
    printf("VENUS enumDevices r=%d n=%u\n", r, n);
    if (r != VK_SUCCESS || n == 0) return 3;
    VkPhysicalDevice pd[8];
    if (n > 8) n = 8;
    r = vkEnumeratePhysicalDevices(inst, &n, pd);
    for (uint32_t i = 0; i < n; i++) {
        VkPhysicalDeviceProperties p;
        vkGetPhysicalDeviceProperties(pd[i], &p);
        printf("VENUS dev %u name=%s api=%u.%u.%u type=%u vendor=0x%x device=0x%x\n",
               i, p.deviceName,
               VK_VERSION_MAJOR(p.apiVersion), VK_VERSION_MINOR(p.apiVersion),
               VK_VERSION_PATCH(p.apiVersion), p.deviceType,
               p.vendorID, p.deviceID);
    }

    uint32_t qn = 0;
    vkGetPhysicalDeviceQueueFamilyProperties(pd[0], &qn, NULL);
    if (qn == 0) { fprintf(stderr, "FAIL no queue family\n"); return 4; }
    VkQueueFamilyProperties qp[16];
    if (qn > 16) qn = 16;
    vkGetPhysicalDeviceQueueFamilyProperties(pd[0], &qn, qp);
    uint32_t qf = 0;
    for (uint32_t i = 0; i < qn; i++) {
        if (qp[i].queueFlags & VK_QUEUE_GRAPHICS_BIT) { qf = i; break; }
    }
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
    r = vkCreateDevice(pd[0], &dci, NULL, &dev);
    printf("VENUS createDevice r=%d dev=%p qf=%u\n", r, (void *)dev, qf);
    if (r != VK_SUCCESS) return 5;

    VkQueue q = VK_NULL_HANDLE;
    vkGetDeviceQueue(dev, qf, 0, &q);

    VkBufferCreateInfo bci = {
        .sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
        .size = 4096,
        .usage = VK_BUFFER_USAGE_TRANSFER_SRC_BIT | VK_BUFFER_USAGE_TRANSFER_DST_BIT,
        .sharingMode = VK_SHARING_MODE_EXCLUSIVE,
    };
    VkBuffer buf = VK_NULL_HANDLE;
    r = vkCreateBuffer(dev, &bci, NULL, &buf);
    printf("VENUS createBuffer r=%d\n", r);
    if (r != VK_SUCCESS) return 6;

    VkMemoryRequirements mr;
    vkGetBufferMemoryRequirements(dev, buf, &mr);
    VkPhysicalDeviceMemoryProperties mp;
    vkGetPhysicalDeviceMemoryProperties(pd[0], &mp);
    uint32_t mi = UINT32_MAX;
    for (uint32_t i = 0; i < mp.memoryTypeCount; i++) {
        if ((mr.memoryTypeBits & (1u << i)) &&
            (mp.memoryTypes[i].propertyFlags &
             (VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT)) ==
             (VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT)) {
            mi = i; break;
        }
    }
    if (mi == UINT32_MAX) { fprintf(stderr, "FAIL no host-visible memory type\n"); return 7; }
    VkMemoryAllocateInfo mai = {
        .sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
        .allocationSize = mr.size,
        .memoryTypeIndex = mi,
    };
    VkDeviceMemory mem = VK_NULL_HANDLE;
    r = vkAllocateMemory(dev, &mai, NULL, &mem);
    printf("VENUS allocateMemory r=%d type=%u size=%llu\n", r, mi,
           (unsigned long long)mr.size);
    if (r != VK_SUCCESS) return 8;
    r = vkBindBufferMemory(dev, buf, mem, 0);
    printf("VENUS bindBufferMemory r=%d\n", r);
    if (r != VK_SUCCESS) return 9;

    void *ptr = NULL;
    r = vkMapMemory(dev, mem, 0, 4096, 0, &ptr);
    printf("VENUS mapMemory r=%d ptr=%p\n", r, ptr);
    if (r != VK_SUCCESS) return 10;
    memset(ptr, 0x5a, 4096);
    printf("VENUS memcheck %02x%02x%02x%02x\n",
           ((unsigned char *)ptr)[0], ((unsigned char *)ptr)[1],
           ((unsigned char *)ptr)[2], ((unsigned char *)ptr)[3]);
    vkUnmapMemory(dev, mem);

    VkCommandPoolCreateInfo pci = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
        .queueFamilyIndex = qf,
    };
    VkCommandPool pool = VK_NULL_HANDLE;
    r = vkCreateCommandPool(dev, &pci, NULL, &pool);
    printf("VENUS createCommandPool r=%d\n", r);
    if (r != VK_SUCCESS) return 11;
    VkCommandBufferAllocateInfo cbai = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
        .commandPool = pool,
        .level = VK_COMMAND_BUFFER_LEVEL_PRIMARY,
        .commandBufferCount = 1,
    };
    VkCommandBuffer cmd;
    r = vkAllocateCommandBuffers(dev, &cbai, &cmd);
    if (r != VK_SUCCESS) return 12;
    VkCommandBufferBeginInfo cbbi = {
        .sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO,
        .flags = iters == 1 ? VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT : 0,
    };
    vkBeginCommandBuffer(cmd, &cbbi);
    vkEndCommandBuffer(cmd);
    VkSubmitInfo si = {
        .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO,
        .commandBufferCount = 1,
        .pCommandBuffers = &cmd,
    };
    struct timespec t0, t1;
    clock_gettime(CLOCK_MONOTONIC, &t0);
    for (int i = 0; i < iters; i++) {
        r = vkQueueSubmit(q, 1, &si, VK_NULL_HANDLE);
        if (r != VK_SUCCESS) { printf("VENUS queueSubmit r=%d iter=%d\n", r, i); return 13; }
        r = vkQueueWaitIdle(q);
        if (r != VK_SUCCESS) { printf("VENUS queueWaitIdle r=%d iter=%d\n", r, i); return 14; }
    }
    clock_gettime(CLOCK_MONOTONIC, &t1);
    double elapsed = (t1.tv_sec - t0.tv_sec) + (t1.tv_nsec - t0.tv_nsec) / 1e9;
    printf("VENUS queueSubmit r=0\n");
    printf("VENUS queueWaitIdle r=0\n");
    if (iters > 1) {
        printf("VENUS_BENCH iters=%d seconds=%.6f ms_per_iter=%.3f iter_per_s=%.1f\n",
               iters, elapsed, elapsed * 1000.0 / iters, iters / elapsed);
    }

    vkDestroyCommandPool(dev, pool, NULL);
    vkFreeMemory(dev, mem, NULL);
    vkDestroyBuffer(dev, buf, NULL);
    vkDestroyDevice(dev, NULL);
    vkDestroyInstance(inst, NULL);
    printf("VENUS_PROBE_OK\n");
    return 0;
}
