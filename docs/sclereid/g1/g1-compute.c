#include <vulkan/vulkan.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <time.h>

#define N 1048576u
#define LOCAL 64u
#define ITERS 20

#define CHECK(x) do { VkResult _r = (x); if (_r != VK_SUCCESS) { fprintf(stderr, "FAIL %s rc=%d line=%d\n", #x, (int)_r, __LINE__); return 1; } } while (0)

static double now_sec(void) {
    struct timespec ts; clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
}

static uint32_t expected(uint32_t v) {
    return (v * 1664525u + 1013904223u) ^ (v >> 7);
}

int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "usage: %s shader.spv\n", argv[0]); return 2; }
    FILE *f = fopen(argv[1], "rb");
    if (!f) { perror("open spv"); return 2; }
    fseek(f, 0, SEEK_END); long spv_size = ftell(f); fseek(f, 0, SEEK_SET);
    if (spv_size <= 0 || (spv_size % 4) != 0) { fprintf(stderr, "bad spv size %ld\n", spv_size); return 2; }
    uint32_t *spv = (uint32_t *)malloc((size_t)spv_size);
    if (!spv || fread(spv, 1, (size_t)spv_size, f) != (size_t)spv_size) { fprintf(stderr, "read spv failed\n"); return 2; }
    fclose(f);

    VkApplicationInfo app = {0};
    app.sType = VK_STRUCTURE_TYPE_APPLICATION_INFO;
    app.pApplicationName = "g1-vk-compute-probe";
    app.applicationVersion = 1;
    app.pEngineName = "none";
    app.apiVersion = VK_API_VERSION_1_1;
    VkInstanceCreateInfo ici = {0};
    ici.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO;
    ici.pApplicationInfo = &app;
    VkInstance instance = VK_NULL_HANDLE;
    CHECK(vkCreateInstance(&ici, NULL, &instance));

    uint32_t ndev = 0;
    CHECK(vkEnumeratePhysicalDevices(instance, &ndev, NULL));
    printf("VK_COMPUTE_DEVICES=%u\n", ndev);
    if (ndev == 0) { fprintf(stderr, "no Vulkan devices\n"); return 1; }
    VkPhysicalDevice *devs = calloc(ndev, sizeof(*devs));
    CHECK(vkEnumeratePhysicalDevices(instance, &ndev, devs));
    VkPhysicalDevice phys = VK_NULL_HANDLE;
    uint32_t qfam = UINT32_MAX;
    for (uint32_t d = 0; d < ndev; ++d) {
        VkPhysicalDeviceProperties p; vkGetPhysicalDeviceProperties(devs[d], &p);
        uint32_t nqf = 0; vkGetPhysicalDeviceQueueFamilyProperties(devs[d], &nqf, NULL);
        VkQueueFamilyProperties *qfs = calloc(nqf, sizeof(*qfs));
        vkGetPhysicalDeviceQueueFamilyProperties(devs[d], &nqf, qfs);
        printf("VK_COMPUTE_DEVICE[%u] name=\"%s\" type=%u api=%u.%u.%u vendor=0x%x device=0x%x queues=%u maxWorkGroupInvocations=%u\n",
               d, p.deviceName, p.deviceType,
               VK_VERSION_MAJOR(p.apiVersion), VK_VERSION_MINOR(p.apiVersion), VK_VERSION_PATCH(p.apiVersion),
               p.vendorID, p.deviceID, nqf, p.limits.maxComputeWorkGroupInvocations);
        for (uint32_t q = 0; q < nqf; ++q) {
            printf("VK_COMPUTE_QUEUE[%u][%u] flags=0x%x count=%u\n", d, q, qfs[q].queueFlags, qfs[q].queueCount);
            if (qfam == UINT32_MAX && (qfs[q].queueFlags & VK_QUEUE_COMPUTE_BIT)) { qfam = q; phys = devs[d]; }
        }
        free(qfs);
        if (phys) {
            VkPhysicalDeviceMemoryProperties mp; vkGetPhysicalDeviceMemoryProperties(phys, &mp);
            printf("VK_COMPUTE_MEMORY types=%u heaps=%u\n", mp.memoryTypeCount, mp.memoryHeapCount);
            for (uint32_t h = 0; h < mp.memoryHeapCount; ++h)
                printf("VK_COMPUTE_HEAP[%u] size=%llu MiB flags=0x%x\n", h,
                       (unsigned long long)(mp.memoryHeaps[h].size / (1024ull * 1024ull)), mp.memoryHeaps[h].flags);
        }
    }
    if (phys == VK_NULL_HANDLE) { fprintf(stderr, "no compute queue\n"); return 1; }

    float prio = 1.0f;
    VkDeviceQueueCreateInfo qci = {0};
    qci.sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO;
    qci.queueFamilyIndex = qfam; qci.queueCount = 1; qci.pQueuePriorities = &prio;
    VkDeviceCreateInfo dci = {0};
    dci.sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO;
    dci.queueCreateInfoCount = 1; dci.pQueueCreateInfos = &qci;
    VkDevice dev = VK_NULL_HANDLE;
    CHECK(vkCreateDevice(phys, &dci, NULL, &dev));
    VkQueue queue = VK_NULL_HANDLE;
    vkGetDeviceQueue(dev, qfam, 0, &queue);

    VkDeviceMemory in_mem, out_mem;
    VkBuffer in_buf, out_buf;
    VkDeviceSize bytes = (VkDeviceSize)N * sizeof(uint32_t);
    VkBufferCreateInfo bci = {0};
    bci.sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO;
    bci.size = bytes; bci.usage = VK_BUFFER_USAGE_STORAGE_BUFFER_BIT;
    bci.sharingMode = VK_SHARING_MODE_EXCLUSIVE;
    CHECK(vkCreateBuffer(dev, &bci, NULL, &in_buf));
    CHECK(vkCreateBuffer(dev, &bci, NULL, &out_buf));
    VkMemoryRequirements req; vkGetBufferMemoryRequirements(dev, in_buf, &req);
    VkPhysicalDeviceMemoryProperties mp; vkGetPhysicalDeviceMemoryProperties(phys, &mp);
    uint32_t mtype = UINT32_MAX;
    for (uint32_t i = 0; i < mp.memoryTypeCount; ++i) {
        if ((req.memoryTypeBits & (1u << i)) &&
            (mp.memoryTypes[i].propertyFlags & (VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT)) ==
            (VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT)) { mtype = i; break; }
    }
    if (mtype == UINT32_MAX) { fprintf(stderr, "no host visible coherent memory\n"); return 1; }
    VkMemoryAllocateInfo mai = {0}; mai.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO;
    mai.allocationSize = req.size; mai.memoryTypeIndex = mtype;
    CHECK(vkAllocateMemory(dev, &mai, NULL, &in_mem));
    CHECK(vkAllocateMemory(dev, &mai, NULL, &out_mem));
    CHECK(vkBindBufferMemory(dev, in_buf, in_mem, 0));
    CHECK(vkBindBufferMemory(dev, out_buf, out_mem, 0));
    uint32_t *inp = NULL, *outp = NULL;
    CHECK(vkMapMemory(dev, in_mem, 0, VK_WHOLE_SIZE, 0, (void **)&inp));
    CHECK(vkMapMemory(dev, out_mem, 0, VK_WHOLE_SIZE, 0, (void **)&outp));
    for (uint32_t i = 0; i < N; ++i) { inp[i] = i * 2654435761u + 17u; outp[i] = 0; }

    VkDescriptorSetLayoutBinding binds[2] = {{0}};
    for (int i = 0; i < 2; ++i) { binds[i].binding = (uint32_t)i; binds[i].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER; binds[i].descriptorCount = 1; binds[i].stageFlags = VK_SHADER_STAGE_COMPUTE_BIT; }
    VkDescriptorSetLayoutCreateInfo dslci = {0}; dslci.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO; dslci.bindingCount = 2; dslci.pBindings = binds;
    VkDescriptorSetLayout dsl; CHECK(vkCreateDescriptorSetLayout(dev, &dslci, NULL, &dsl));
    VkPipelineLayoutCreateInfo plci = {0}; plci.sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO; plci.setLayoutCount = 1; plci.pSetLayouts = &dsl;
    VkPipelineLayout pl; CHECK(vkCreatePipelineLayout(dev, &plci, NULL, &pl));

    VkShaderModuleCreateInfo smci = {0}; smci.sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO; smci.codeSize = (size_t)spv_size; smci.pCode = spv;
    VkShaderModule sm; CHECK(vkCreateShaderModule(dev, &smci, NULL, &sm));
    VkComputePipelineCreateInfo cpci = {0}; cpci.sType = VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO;
    cpci.stage.sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO; cpci.stage.stage = VK_SHADER_STAGE_COMPUTE_BIT;
    cpci.stage.module = sm; cpci.stage.pName = "main"; cpci.layout = pl;
    VkPipeline pipe; CHECK(vkCreateComputePipelines(dev, VK_NULL_HANDLE, 1, &cpci, NULL, &pipe));

    VkDescriptorPoolSize poolsz = { VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 2 };
    VkDescriptorPoolCreateInfo dpci = {0}; dpci.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO; dpci.maxSets = 1; dpci.poolSizeCount = 1; dpci.pPoolSizes = &poolsz;
    VkDescriptorPool dp; CHECK(vkCreateDescriptorPool(dev, &dpci, NULL, &dp));
    VkDescriptorSetAllocateInfo dsai = {0}; dsai.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO; dsai.descriptorPool = dp; dsai.descriptorSetCount = 1; dsai.pSetLayouts = &dsl;
    VkDescriptorSet ds; CHECK(vkAllocateDescriptorSets(dev, &dsai, &ds));
    VkDescriptorBufferInfo dbi[2] = {{ in_buf, 0, VK_WHOLE_SIZE }, { out_buf, 0, VK_WHOLE_SIZE }};
    VkWriteDescriptorSet wds[2] = {{0}};
    for (int i = 0; i < 2; ++i) {
        wds[i].sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET; wds[i].dstSet = ds; wds[i].dstBinding = (uint32_t)i;
        wds[i].descriptorCount = 1; wds[i].descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER; wds[i].pBufferInfo = &dbi[i];
    }
    vkUpdateDescriptorSets(dev, 2, wds, 0, NULL);

    VkCommandPoolCreateInfo cpi = {0}; cpi.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO; cpi.queueFamilyIndex = qfam;
    VkCommandPool cmdpool; CHECK(vkCreateCommandPool(dev, &cpi, NULL, &cmdpool));
    VkCommandBufferAllocateInfo cbai = {0}; cbai.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO; cbai.commandPool = cmdpool; cbai.level = VK_COMMAND_BUFFER_LEVEL_PRIMARY; cbai.commandBufferCount = 1;
    VkCommandBuffer cmd; CHECK(vkAllocateCommandBuffers(dev, &cbai, &cmd));
    VkCommandBufferBeginInfo cbbi = {0}; cbbi.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO; cbbi.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
    CHECK(vkBeginCommandBuffer(cmd, &cbbi));
    vkCmdBindPipeline(cmd, VK_PIPELINE_BIND_POINT_COMPUTE, pipe);
    vkCmdBindDescriptorSets(cmd, VK_PIPELINE_BIND_POINT_COMPUTE, pl, 0, 1, &ds, 0, NULL);
    vkCmdDispatch(cmd, (N + LOCAL - 1) / LOCAL, 1, 1);
    CHECK(vkEndCommandBuffer(cmd));
    VkFenceCreateInfo fci = {0}; fci.sType = VK_STRUCTURE_TYPE_FENCE_CREATE_INFO;
    VkFence fence; CHECK(vkCreateFence(dev, &fci, NULL, &fence));
    VkSubmitInfo si = {0}; si.sType = VK_STRUCTURE_TYPE_SUBMIT_INFO; si.commandBufferCount = 1; si.pCommandBuffers = &cmd;
    double t0 = now_sec();
    CHECK(vkQueueSubmit(queue, 1, &si, fence));
    CHECK(vkWaitForFences(dev, 1, &fence, VK_TRUE, 30000000000ull));
    double t1 = now_sec();

    uint32_t bad = 0;
    for (uint32_t i = 0; i < N; ++i) {
        uint32_t e = expected(inp[i]);
        if (outp[i] != e) {
            if (bad < 4) printf("MISMATCH i=%u got=%u expected=%u\n", i, outp[i], e);
            bad++;
        }
    }
    printf("VK_COMPUTE_CORRECT_N=%u bad=%u single_ms=%.3f sample0=%u expected0=%u sampleLast=%u expectedLast=%u\n",
           N, bad, (t1 - t0) * 1000.0, outp[0], expected(inp[0]), outp[N - 1], expected(inp[N - 1]));

    CHECK(vkResetCommandBuffer(cmd, 0)); CHECK(vkBeginCommandBuffer(cmd, &cbbi));
    vkCmdBindPipeline(cmd, VK_PIPELINE_BIND_POINT_COMPUTE, pipe);
    vkCmdBindDescriptorSets(cmd, VK_PIPELINE_BIND_POINT_COMPUTE, pl, 0, 1, &ds, 0, NULL);
    for (int i = 0; i < ITERS; ++i) vkCmdDispatch(cmd, (N + LOCAL - 1) / LOCAL, 1, 1);
    CHECK(vkEndCommandBuffer(cmd));
    CHECK(vkResetFences(dev, 1, &fence));
    double t2 = now_sec();
    CHECK(vkQueueSubmit(queue, 1, &si, fence));
    CHECK(vkWaitForFences(dev, 1, &fence, VK_TRUE, 30000000000ull));
    double t3 = now_sec();
    double ms = (t3 - t2) * 1000.0;
    double mops = ((double)N * ITERS) / (t3 - t2) / 1e6;
    printf("VK_COMPUTE_BENCH iters=%d total_ms=%.3f Msamples_per_s=%.1f\n", ITERS, ms, mops);
    if (bad != 0) { fprintf(stderr, "COMPUTE_MISMATCH\n"); return 1; }
    printf("VK_COMPUTE_PROBE_OK\n");

    vkDestroyFence(dev, fence, NULL);
    vkDestroyCommandPool(dev, cmdpool, NULL);
    vkDestroyDescriptorPool(dev, dp, NULL);
    vkDestroyPipeline(dev, pipe, NULL);
    vkDestroyShaderModule(dev, sm, NULL);
    vkDestroyPipelineLayout(dev, pl, NULL);
    vkDestroyDescriptorSetLayout(dev, dsl, NULL);
    vkDestroyBuffer(dev, in_buf, NULL); vkDestroyBuffer(dev, out_buf, NULL);
    vkFreeMemory(dev, in_mem, NULL); vkFreeMemory(dev, out_mem, NULL);
    vkDestroyDevice(dev, NULL);
    vkDestroyInstance(instance, NULL);
    free(spv); free(devs);
    return 0;
}
