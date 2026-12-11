/* Two 2x1 RGBA8 array layers, cleared independently and packed into staging memory. */
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <vulkan/vulkan.h>
#define V(call)                                                                                    \
  do {                                                                                             \
    VkResult r = (call);                                                                           \
    if (r != VK_SUCCESS) {                                                                         \
      fprintf(stderr, "%s: VkResult %d\n", #call, r);                                              \
      exit(2);                                                                                     \
    }                                                                                              \
  } while (0)
static VkPhysicalDevice phys;
static VkDevice d;
static VkDeviceMemory alloc(VkMemoryRequirements m, VkMemoryPropertyFlags flags) {
  VkPhysicalDeviceMemoryProperties p;
  vkGetPhysicalDeviceMemoryProperties(phys, &p);
  uint32_t i = 0;
  for (; i < p.memoryTypeCount; i++)
    if ((m.memoryTypeBits & (1u << i)) && (p.memoryTypes[i].propertyFlags & flags) == flags)
      break;
  assert(i < p.memoryTypeCount);
  VkDeviceMemory mem;
  VkMemoryAllocateInfo a = {.sType = VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO,
                            .allocationSize = m.size,
                            .memoryTypeIndex = i};
  V(vkAllocateMemory(d, &a, NULL, &mem));
  return mem;
}
int main(int argc, char **argv) {
  (void)argv;
  VkInstance inst;
  VkInstanceCreateInfo ic = {.sType = VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO};
  V(vkCreateInstance(&ic, NULL, &inst));
  uint32_t n = 0;
  V(vkEnumeratePhysicalDevices(inst, &n, NULL));
  assert(n);
  VkPhysicalDevice dev[n];
  V(vkEnumeratePhysicalDevices(inst, &n, dev));
  for (uint32_t i = 0; i < n; i++) {
    VkPhysicalDeviceProperties p;
    vkGetPhysicalDeviceProperties(dev[i], &p);
    printf("Vulkan device=%s type=%u vendor=%04x device=%04x driver=%u\n", p.deviceName,
           p.deviceType, p.vendorID, p.deviceID, p.driverVersion);
    if (argc == 1 || p.deviceType == VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU ||
        p.deviceType == VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU ||
        p.deviceType == VK_PHYSICAL_DEVICE_TYPE_VIRTUAL_GPU) {
      phys = dev[i];
      break;
    }
  }
  if (!phys)
    return 3;
  vkGetPhysicalDeviceQueueFamilyProperties(phys, &n, NULL);
  VkQueueFamilyProperties props[n];
  vkGetPhysicalDeviceQueueFamilyProperties(phys, &n, props);
  uint32_t q = 0;
  while (q < n && !(props[q].queueFlags & VK_QUEUE_GRAPHICS_BIT))
    q++;
  assert(q < n);
  float priority = 1;
  VkDeviceQueueCreateInfo qi = {.sType = VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO,
                                .queueFamilyIndex = q,
                                .queueCount = 1,
                                .pQueuePriorities = &priority};
  VkDeviceCreateInfo di = {.sType = VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO,
                           .queueCreateInfoCount = 1,
                           .pQueueCreateInfos = &qi};
  V(vkCreateDevice(phys, &di, NULL, &d));
  VkQueue queue;
  vkGetDeviceQueue(d, q, 0, &queue);
  VkImageCreateInfo ii = {.sType = VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
                          .imageType = VK_IMAGE_TYPE_2D,
                          .format = VK_FORMAT_R8G8B8A8_UNORM,
                          .extent = {2, 1, 1},
                          .mipLevels = 1,
                          .arrayLayers = 2,
                          .samples = VK_SAMPLE_COUNT_1_BIT,
                          .tiling = VK_IMAGE_TILING_OPTIMAL,
                          .usage =
                              VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT};
  VkImage image;
  V(vkCreateImage(d, &ii, NULL, &image));
  VkMemoryRequirements m;
  vkGetImageMemoryRequirements(d, image, &m);
  V(vkBindImageMemory(d, image, alloc(m, 0), 0));
  VkBufferCreateInfo bi = {.sType = VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO,
                           .size = 16,
                           .usage = VK_BUFFER_USAGE_TRANSFER_DST_BIT};
  VkBuffer buf;
  V(vkCreateBuffer(d, &bi, NULL, &buf));
  vkGetBufferMemoryRequirements(d, buf, &m);
  VkDeviceMemory stage =
      alloc(m, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT | VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
  V(vkBindBufferMemory(d, buf, stage, 0));
  VkCommandPool pool;
  VkCommandPoolCreateInfo pi = {.sType = VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO,
                                .queueFamilyIndex = q};
  V(vkCreateCommandPool(d, &pi, NULL, &pool));
  VkCommandBuffer cmd;
  VkCommandBufferAllocateInfo ai = {.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO,
                                    .commandPool = pool,
                                    .commandBufferCount = 1};
  V(vkAllocateCommandBuffers(d, &ai, &cmd));
  VkCommandBufferBeginInfo begin = {.sType = VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};
  V(vkBeginCommandBuffer(cmd, &begin));
  VkImageMemoryBarrier b = {.sType = VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER,
                            .dstAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT,
                            .oldLayout = VK_IMAGE_LAYOUT_UNDEFINED,
                            .newLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL,
                            .srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
                            .dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED,
                            .image = image,
                            .subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, 2}};
  vkCmdPipelineBarrier(cmd, VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 0,
                       NULL, 0, NULL, 1, &b);
  for (int i = 0; i < 2; i++) {
    VkClearColorValue col = {.float32 = {1 - i, i, 1, 1}};
    VkImageSubresourceRange range = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, i, 1};
    vkCmdClearColorImage(cmd, image, b.newLayout, &col, 1, &range);
  }
  b.oldLayout = b.newLayout;
  b.newLayout = VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL;
  b.srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT;
  b.dstAccessMask = VK_ACCESS_TRANSFER_READ_BIT;
  vkCmdPipelineBarrier(cmd, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 0,
                       NULL, 0, NULL, 1, &b);
  VkBufferImageCopy copy = {.imageSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, 2},
                            .imageExtent = {2, 1, 1}};
  vkCmdCopyImageToBuffer(cmd, image, b.newLayout, buf, 1, &copy);
  VkMemoryBarrier host = {.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER,
                          .srcAccessMask = VK_ACCESS_TRANSFER_WRITE_BIT,
                          .dstAccessMask = VK_ACCESS_HOST_READ_BIT};
  vkCmdPipelineBarrier(cmd, VK_PIPELINE_STAGE_TRANSFER_BIT, VK_PIPELINE_STAGE_HOST_BIT, 0, 1, &host,
                       0, NULL, 0, NULL);
  V(vkEndCommandBuffer(cmd));
  VkSubmitInfo sub = {
      .sType = VK_STRUCTURE_TYPE_SUBMIT_INFO, .commandBufferCount = 1, .pCommandBuffers = &cmd};
  V(vkQueueSubmit(queue, 1, &sub, VK_NULL_HANDLE));
  V(vkQueueWaitIdle(queue));
  void *p;
  V(vkMapMemory(d, stage, 0, 16, 0, &p));
  printf("VK_RGBA=");
  for (int i = 0; i < 16; i++)
    printf("%02x", ((unsigned char *)p)[i]);
  puts("");
}
