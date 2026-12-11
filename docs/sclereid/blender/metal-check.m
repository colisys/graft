#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
int main(void) { @autoreleasepool {
 for (id<MTLDevice> d in MTLCopyAllDevices())
   printf("device=%s Mac1=%d Mac2=%d argbuffers_tier2=%d barycentrics=%d\n", d.name.UTF8String, [d supportsFamily:MTLGPUFamilyMac1], [d supportsFamily:MTLGPUFamilyMac2], [d argumentBuffersSupport] == MTLArgumentBuffersTier2, [d supportsShaderBarycentricCoordinates]);
} return 0; }
