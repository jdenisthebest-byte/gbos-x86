#!/usr/bin/env python3
"""Run from the Mesa source root; idempotent.

1. YV12 AndroidHardwareBuffer import:
   RADV's own vkGetAndroidHardwareBufferPropertiesANDROID returns format UNDEFINED / externalFormat 0 for a YV12 buffer, so Skia fails
   ("Failed to create valid YCbCr conversion information") and SurfaceFlinger aborts. Renaming it makes the entrypoint table fall back to
   the common vk_common_ implementation, which reports YV12 as external format G8_B8_R8_3PLANE_420.

2. Disable TMZ protected memory:
   FideBookOS Android's minigbm backend cannot allocate TMZ-protected buffers. Disable RADV's TMZ capability so Android does not select
   protected rendering paths that the allocator cannot satisfy.

3. Multi-queue hardware GFX context multiplexing (queueCount = 4 on RADV_QUEUE_GENERAL):
   Android 17 HWUI (ro.hwui.use_vulkan=true) asserts queueFamilyProperties.queueCount >= 2 on the graphics queue family. Each secondary
   RADV_QUEUE_GENERAL queue (idx > 0) creates its own dedicated kernel amdgpu_ctx entity scheduled natively onto GFX ring 0.

4. FideBookOS Hardware GPU Scroll Motion Blur (radv_QueueSignalReleaseImageANDROID):
   Adds velocity-gated 7-tap Gaussian shutter motion blur on swapchain release for App Menu (NexusLauncher), Settings, and Control Center
   (SystemUI), with zero stop-frame ghosting and live toggle via persist.fidebook.motion_blur."""
import sys

P = 'src/amd/vulkan/radv_android.c'
OLD = 'VkResult\nradv_GetAndroidHardwareBufferPropertiesANDROID('
NEW = 'static VkResult __attribute__((unused))\nfidebook_unused_radv_GetAndroidHardwareBufferPropertiesANDROID('
PREV_GBOS = 'static VkResult __attribute__((unused))\ngbos_unused_radv_GetAndroidHardwareBufferPropertiesANDROID('

ANB_USAGE_OLD = '   VkImageCreateInfo updated_base_info = *base_info;'
ANB_USAGE_NEW = '''   VkImageCreateInfo updated_base_info = *base_info;
   updated_base_info.usage |= VK_IMAGE_USAGE_TRANSFER_SRC_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT;'''

WSI_USAGE_OLD = '''   if (!vk_image_is_android_native_buffer_alias(&image->vk) || !create_info)
      return VK_ERROR_INVALID_EXTERNAL_HANDLE;'''
WSI_USAGE_NEW = '''   if (!vk_image_is_android_native_buffer_alias(&image->vk) || !create_info)
      return VK_ERROR_INVALID_EXTERNAL_HANDLE;
   create_info->usage |= VK_IMAGE_USAGE_TRANSFER_SRC_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT;
   image->vk.usage |= VK_IMAGE_USAGE_TRANSFER_SRC_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT;'''

MBLUR_INC_OLD = '''bool
radv_android_gralloc_supports_format(VkFormat format, VkImageUsageFlags2KHR usage)'''
MBLUR_INC_NEW = '''#include "fidebook_mblur.h"

bool
radv_android_gralloc_supports_format(VkFormat format, VkImageUsageFlags2KHR usage)'''

DH_P = 'src/amd/vulkan/radv_device.h'
DH_OLD = '''   struct radv_queue *queues;
   uint32_t queue_count;'''
DH_NEW = '''   struct radv_queue *queues;
   uint32_t queue_count;
   void *fidebook_mblur;'''

DC_P = 'src/amd/vulkan/radv_device.c'
DC_OLD = '''   for (unsigned i = 0; i < device->queue_count; i++)
      radv_queue_finish(&device->queues[i]);'''
DC_NEW = '''#if DETECT_OS_ANDROID
   extern void fidebook_mblur_device_finish(struct radv_device *device);
   fidebook_mblur_device_finish(device);
#endif
   for (unsigned i = 0; i < device->queue_count; i++)
      radv_queue_finish(&device->queues[i]);'''

TMZ_P = 'src/amd/vulkan/radv_physical_device.c'
TMZ_OLD = '''bool
radv_tmz_enabled(const struct radv_physical_device *pdev)
{
   const struct radv_instance *instance = radv_physical_device_instance(pdev);

   /* TODO: Fix GFX/SDMA rings hang on GFX9 APUs. */
   const bool radv_supports_tmz = pdev->info.gfx_level >= GFX10 || pdev->info.family == CHIP_VEGA10;

   return pdev->info.has_tmz_support && radv_supports_tmz && !(RADV_DEBUG(instance, NO_TMZ));
}'''
TMZ_NEW = '''bool
radv_tmz_enabled(const struct radv_physical_device *pdev)
{
    (void)pdev;
   return false;
}'''
TMZ_PREVIOUS = '''bool
radv_tmz_enabled(const struct radv_physical_device *pdev)
{
   return false;
}'''

GFX_QCOUNT_OLD = '''         *pQueueFamilyProperties[idx] = (VkQueueFamilyProperties){
            .queueFlags = gfx_flags | radv_queue_family_protected_flag(pdev, RADV_QUEUE_GENERAL),
            .queueCount = 1,
            .timestampValidBits = 64,
            .minImageTransferGranularity = (VkExtent3D){1, 1, 1},
         };'''
GFX_QCOUNT_NEW = '''         *pQueueFamilyProperties[idx] = (VkQueueFamilyProperties){
            .queueFlags = gfx_flags | radv_queue_family_protected_flag(pdev, RADV_QUEUE_GENERAL),
            .queueCount = 4,
            .timestampValidBits = 64,
            .minImageTransferGranularity = (VkExtent3D){1, 1, 1},
         };'''

QH_P = 'src/amd/vulkan/radv_queue.h'
QH_OLD = '''   uint64_t last_shader_upload_seq;
   bool sqtt_present;

   VkCommandPool utrace_command_pool;
};'''
QH_NEW = '''   uint64_t last_shader_upload_seq;
   bool sqtt_present;
   bool dedicated_hw_ctx;

   VkCommandPool utrace_command_pool;
};

static inline uint32_t
radv_queue_hw_ring_index(const struct radv_queue *queue)
{
   return queue->state.qf == RADV_QUEUE_GENERAL ? 0 : queue->vk.index_in_family;
}'''

QC_P = 'src/amd/vulkan/radv_queue.c'
QC_SUBMIT1_OLD = '''   struct radv_winsys_submit_info submit = {
      .ip_type = radv_queue_ring(queue),
      .queue_index = queue->vk.index_in_family,
      .secure = submission->is_protected,
   };'''
QC_SUBMIT1_NEW = '''   struct radv_winsys_submit_info submit = {
      .ip_type = radv_queue_ring(queue),
      .queue_index = radv_queue_hw_ring_index(queue),
      .secure = submission->is_protected,
   };'''

QC_SUBMIT2_OLD = '''   struct radv_winsys_submit_info submit = {
      .ip_type = radv_queue_ring(queue),
      .queue_index = queue->vk.index_in_family,
      .cs_array = cs_array,'''
QC_SUBMIT2_NEW = '''   struct radv_winsys_submit_info submit = {
      .ip_type = radv_queue_ring(queue),
      .queue_index = radv_queue_hw_ring_index(queue),
      .cs_array = cs_array,'''

QC_SUBMIT3_OLD = '''   struct radv_winsys_submit_info submit = {
      .ip_type = radv_queue_ring(queue),
      .queue_index = queue->vk.index_in_family,
      .cs_array = &cs,
      .cs_count = 1,
   };'''
QC_SUBMIT3_NEW = '''   struct radv_winsys_submit_info submit = {
      .ip_type = radv_queue_ring(queue),
      .queue_index = radv_queue_hw_ring_index(queue),
      .cs_array = &cs,
      .cs_count = 1,
   };'''

QC_INIT_OLD = '''   if (queue->state.qf == RADV_QUEUE_VIDEO_ENC && device->hw_vcn_enc_ctx)
      queue->hw_ctx = device->hw_vcn_enc_ctx;
   else
      queue->hw_ctx = device->hw_ctx[queue->priority];

   VkResult result = vk_queue_init(&queue->vk, &device->vk, create_info, idx);
   if (result != VK_SUCCESS)
      return result;'''
QC_INIT_NEW = '''   queue->dedicated_hw_ctx = false;
   if (queue->state.qf == RADV_QUEUE_VIDEO_ENC && device->hw_vcn_enc_ctx) {
      queue->hw_ctx = device->hw_vcn_enc_ctx;
   } else if (queue->state.qf == RADV_QUEUE_GENERAL && idx > 0) {
      VkResult ctx_result = device->ws->ctx_create(device->ws, queue->priority, &queue->hw_ctx);
      if (ctx_result != VK_SUCCESS)
         return ctx_result;
      queue->dedicated_hw_ctx = true;
   } else {
      queue->hw_ctx = device->hw_ctx[queue->priority];
   }

   VkResult result = vk_queue_init(&queue->vk, &device->vk, create_info, idx);
   if (result != VK_SUCCESS) {
      if (queue->dedicated_hw_ctx) {
         device->ws->ctx_destroy(queue->hw_ctx);
         queue->hw_ctx = NULL;
         queue->dedicated_hw_ctx = false;
      }
      return result;
   }'''

QC_FAIL_OLD = '''fail:
   vk_queue_finish(&queue->vk);
   return result;
}'''
QC_FAIL_NEW = '''fail:
   vk_queue_finish(&queue->vk);
   if (queue->dedicated_hw_ctx) {
      device->ws->ctx_destroy(queue->hw_ctx);
      queue->hw_ctx = NULL;
      queue->dedicated_hw_ctx = false;
   }
   return result;
}'''

QC_FINI_OLD = '''   radv_queue_state_finish(&queue->state, device);
   vk_queue_finish(&queue->vk);
}'''
QC_FINI_NEW = '''   radv_queue_state_finish(&queue->state, device);
   vk_queue_finish(&queue->vk);
   if (queue->dedicated_hw_ctx) {
      device->ws->ctx_destroy(queue->hw_ctx);
      queue->hw_ctx = NULL;
      queue->dedicated_hw_ctx = false;
   }
}'''

QDBG_P = 'src/amd/vulkan/tools/radv_debug_hang.c'
QDBG_OLD1 = '   if (!ws->ctx_wait_idle(queue->hw_ctx, ring, queue->vk.index_in_family))'
QDBG_NEW1 = '   if (!ws->ctx_wait_idle(queue->hw_ctx, ring, radv_queue_hw_ring_index(queue)))'
QDBG_OLD2 = '   ws->ctx_wait_idle(queue->hw_ctx, ring, queue->vk.index_in_family);'
QDBG_NEW2 = '   ws->ctx_wait_idle(queue->hw_ctx, ring, radv_queue_hw_ring_index(queue));'


def patch_once(path, old, new, previous=None):
    source = open(path).read()
    if new in source:
        print('already patched:', path)
    elif previous and previous in source:
        open(path, 'w').write(source.replace(previous, new, 1))
        print('updated patch:', path)
    elif source.count(old) != 1:
        sys.exit(f'{path}: anchor found {source.count(old)} times:\n{old}')
    else:
        open(path, 'w').write(source.replace(old, new, 1))
        print('patched:', path)


patch_once(P, OLD, NEW, PREV_GBOS)
patch_once(P, ANB_USAGE_OLD, ANB_USAGE_NEW)
patch_once(P, WSI_USAGE_OLD, WSI_USAGE_NEW)
patch_once(P, MBLUR_INC_OLD, MBLUR_INC_NEW)
patch_once(DH_P, DH_OLD, DH_NEW)
patch_once(DC_P, DC_OLD, DC_NEW)
patch_once(TMZ_P, TMZ_OLD, TMZ_NEW, TMZ_PREVIOUS)
patch_once(TMZ_P, GFX_QCOUNT_OLD, GFX_QCOUNT_NEW)
patch_once(QH_P, QH_OLD, QH_NEW)
patch_once(QC_P, QC_SUBMIT1_OLD, QC_SUBMIT1_NEW)
patch_once(QC_P, QC_SUBMIT3_OLD, QC_SUBMIT3_NEW)
patch_once(QC_P, QC_SUBMIT2_OLD, QC_SUBMIT2_NEW)
patch_once(QC_P, QC_INIT_OLD, QC_INIT_NEW)
patch_once(QC_P, QC_FAIL_OLD, QC_FAIL_NEW)
patch_once(QC_P, QC_FINI_OLD, QC_FINI_NEW)
patch_once(QDBG_P, QDBG_OLD1, QDBG_NEW1)
patch_once(QDBG_P, QDBG_OLD2, QDBG_NEW2)

for check_p in (QC_P, QDBG_P):
    if 'queue->vk.index_in_family' in open(check_p).read():
        sys.exit(f'{check_p}: unpatched queue->vk.index_in_family remains')
