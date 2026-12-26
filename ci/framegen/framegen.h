// Frame generation x2 for the ReXGlue Vulkan presenter (wired in by ci/framegen.py).
#pragma once

#include <cstdlib>
#include <time.h>

#include "gpu/xenos/host/vulkan/framegen/mid_spv.h"
#include "gpu/xenos/host/vulkan/framegen/motion_spv.h"
#include "gpu/xenos/host/vulkan/vulkan_objects.h"

namespace rex {
namespace gpu {
namespace vulkan {

class Framegen {
 public:
  static constexpr uint32_t kSlots = 3;

  static bool Requested() {
    const char* value = std::getenv("FC3_FRAMEGEN");
    return value && value[0] == '1';
  }

  static uint64_t Now() {
#if defined(__APPLE__)
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
#else
    timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return uint64_t(t.tv_sec) * 1000000000ull + uint64_t(t.tv_nsec);
#endif
  }

  bool Initialize(const VulkanDevice* device, VkSampler sampler, VkShaderModule vertex_shader) {
    device_ = device;
    vertex_shader_ = vertex_shader;
    const VulkanDevice::Functions& dfn = device_->GetFunctions();
    const VkDevice vk = device_->GetDevice();

    VkDescriptorSetLayoutBinding bindings[4] = {};
    for (uint32_t i = 0; i < 4; ++i) {
      bindings[i].binding = i;
      bindings[i].descriptorCount = 1;
      bindings[i].descriptorType = i < 2 ? VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER
                                         : VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
      bindings[i].stageFlags = VK_SHADER_STAGE_COMPUTE_BIT | VK_SHADER_STAGE_FRAGMENT_BIT;
      if (i < 2) bindings[i].pImmutableSamplers = &sampler;
    }
    VkDescriptorSetLayoutCreateInfo set_info = {};
    set_info.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_LAYOUT_CREATE_INFO;
    set_info.bindingCount = 4;
    set_info.pBindings = bindings;
    if (dfn.vkCreateDescriptorSetLayout(vk, &set_info, nullptr, &set_layout_) != VK_SUCCESS) {
      return false;
    }

    VkPushConstantRange compute_range = {VK_SHADER_STAGE_COMPUTE_BIT, 0, sizeof(MotionConstants)};
    VkPushConstantRange graphics_ranges[2] = {
        {VK_SHADER_STAGE_VERTEX_BIT, 0, 16},
        {VK_SHADER_STAGE_FRAGMENT_BIT, 16, sizeof(MidConstants)}};
    VkPipelineLayoutCreateInfo layout_info = {};
    layout_info.sType = VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO;
    layout_info.setLayoutCount = 1;
    layout_info.pSetLayouts = &set_layout_;
    layout_info.pushConstantRangeCount = 1;
    layout_info.pPushConstantRanges = &compute_range;
    if (dfn.vkCreatePipelineLayout(vk, &layout_info, nullptr, &compute_layout_) != VK_SUCCESS) {
      return false;
    }
    layout_info.pushConstantRangeCount = 2;
    layout_info.pPushConstantRanges = graphics_ranges;
    if (dfn.vkCreatePipelineLayout(vk, &layout_info, nullptr, &graphics_layout_) != VK_SUCCESS) {
      return false;
    }

    motion_module_ = CreateModule(kMotionSpirv, sizeof(kMotionSpirv));
    mid_module_ = CreateModule(kMidSpirv, sizeof(kMidSpirv));
    if (!motion_module_ || !mid_module_) return false;

    VkComputePipelineCreateInfo compute_info = {};
    compute_info.sType = VK_STRUCTURE_TYPE_COMPUTE_PIPELINE_CREATE_INFO;
    compute_info.stage.sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO;
    compute_info.stage.stage = VK_SHADER_STAGE_COMPUTE_BIT;
    compute_info.stage.module = motion_module_;
    compute_info.stage.pName = "main";
    compute_info.layout = compute_layout_;
    if (dfn.vkCreateComputePipelines(vk, VK_NULL_HANDLE, 1, &compute_info, nullptr,
                                     &compute_pipeline_) != VK_SUCCESS) {
      return false;
    }

    VkDescriptorPoolSize sizes[2] = {{VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER, 2 * kSlots},
                                     {VK_DESCRIPTOR_TYPE_STORAGE_BUFFER, 2 * kSlots}};
    VkDescriptorPoolCreateInfo pool_info = {};
    pool_info.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_POOL_CREATE_INFO;
    pool_info.maxSets = kSlots;
    pool_info.poolSizeCount = 2;
    pool_info.pPoolSizes = sizes;
    if (dfn.vkCreateDescriptorPool(vk, &pool_info, nullptr, &pool_) != VK_SUCCESS) {
      return false;
    }
    for (Slot& slot : slots_) {
      VkDescriptorSetAllocateInfo allocate = {};
      allocate.sType = VK_STRUCTURE_TYPE_DESCRIPTOR_SET_ALLOCATE_INFO;
      allocate.descriptorPool = pool_;
      allocate.descriptorSetCount = 1;
      allocate.pSetLayouts = &set_layout_;
      if (dfn.vkAllocateDescriptorSets(vk, &allocate, &slot.set) != VK_SUCCESS) return false;
    }
    // Vectors for frames of up to 2048x1152.
    for (Slot& slot : slots_) {
      for (int i = 0; i < 2; ++i) {
        if (!objects::CreateDedicatedAllocationBuffer(
                device_, kBufferSize, VK_BUFFER_USAGE_STORAGE_BUFFER_BIT,
                objects::MemoryPurpose::kDeviceLocal, slot.buffer[i], slot.memory[i])) {
          return false;
        }
        VkDescriptorBufferInfo buffer = {slot.buffer[i], 0, VK_WHOLE_SIZE};
        VkWriteDescriptorSet write = {};
        write.sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET;
        write.dstSet = slot.set;
        write.dstBinding = 2 + i;
        write.descriptorCount = 1;
        write.descriptorType = VK_DESCRIPTOR_TYPE_STORAGE_BUFFER;
        write.pBufferInfo = &buffer;
        dfn.vkUpdateDescriptorSets(vk, 1, &write, 0, nullptr);
      }
    }
    ready_ = true;
    return true;
  }

  bool ready() const { return ready_; }

  // The caller has waited for every paint submission before calling this.
  void DestroyPipeline() {
    if (graphics_pipeline_ != VK_NULL_HANDLE) {
      device_->GetFunctions().vkDestroyPipeline(device_->GetDevice(), graphics_pipeline_, nullptr);
      graphics_pipeline_ = VK_NULL_HANDLE;
    }
  }

  void Destroy() {
    if (!device_) return;
    const VulkanDevice::Functions& dfn = device_->GetFunctions();
    const VkDevice vk = device_->GetDevice();
    DestroyPipeline();
    for (Slot& slot : slots_) {
      for (int i = 0; i < 2; ++i) {
        if (slot.buffer[i]) dfn.vkDestroyBuffer(vk, slot.buffer[i], nullptr);
        if (slot.memory[i]) dfn.vkFreeMemory(vk, slot.memory[i], nullptr);
      }
      slot = Slot();
    }
    if (pool_) dfn.vkDestroyDescriptorPool(vk, pool_, nullptr);
    if (compute_pipeline_) dfn.vkDestroyPipeline(vk, compute_pipeline_, nullptr);
    if (compute_layout_) dfn.vkDestroyPipelineLayout(vk, compute_layout_, nullptr);
    if (graphics_layout_) dfn.vkDestroyPipelineLayout(vk, graphics_layout_, nullptr);
    if (set_layout_) dfn.vkDestroyDescriptorSetLayout(vk, set_layout_, nullptr);
    if (motion_module_) dfn.vkDestroyShaderModule(vk, motion_module_, nullptr);
    if (mid_module_) dfn.vkDestroyShaderModule(vk, mid_module_, nullptr);
    device_ = nullptr;
    ready_ = false;
  }

  VkRenderPass pipeline_render_pass() const { return graphics_render_pass_; }
  VkFormat pipeline_format() const { return graphics_format_; }
  bool has_pipeline() const { return graphics_pipeline_ != VK_NULL_HANDLE; }

  bool CreatePipeline(VkRenderPass render_pass, VkFormat format) {
    VkPipelineShaderStageCreateInfo stages[2] = {};
    for (int i = 0; i < 2; ++i) {
      stages[i].sType = VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO;
      stages[i].pName = "main";
    }
    stages[0].stage = VK_SHADER_STAGE_VERTEX_BIT;
    stages[0].module = vertex_shader_;
    stages[1].stage = VK_SHADER_STAGE_FRAGMENT_BIT;
    stages[1].module = mid_module_;
    VkPipelineVertexInputStateCreateInfo vertex_input = {};
    vertex_input.sType = VK_STRUCTURE_TYPE_PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO;
    VkPipelineInputAssemblyStateCreateInfo assembly = {};
    assembly.sType = VK_STRUCTURE_TYPE_PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO;
    assembly.topology = VK_PRIMITIVE_TOPOLOGY_TRIANGLE_STRIP;
    VkPipelineViewportStateCreateInfo viewport = {};
    viewport.sType = VK_STRUCTURE_TYPE_PIPELINE_VIEWPORT_STATE_CREATE_INFO;
    viewport.viewportCount = 1;
    viewport.scissorCount = 1;
    VkPipelineRasterizationStateCreateInfo raster = {};
    raster.sType = VK_STRUCTURE_TYPE_PIPELINE_RASTERIZATION_STATE_CREATE_INFO;
    raster.lineWidth = 1.0f;
    VkPipelineMultisampleStateCreateInfo multisample = {};
    multisample.sType = VK_STRUCTURE_TYPE_PIPELINE_MULTISAMPLE_STATE_CREATE_INFO;
    multisample.rasterizationSamples = VK_SAMPLE_COUNT_1_BIT;
    VkPipelineColorBlendAttachmentState attachment = {};
    attachment.colorWriteMask = 0xF;
    VkPipelineColorBlendStateCreateInfo blend = {};
    blend.sType = VK_STRUCTURE_TYPE_PIPELINE_COLOR_BLEND_STATE_CREATE_INFO;
    blend.attachmentCount = 1;
    blend.pAttachments = &attachment;
    const VkDynamicState dynamic_states[] = {VK_DYNAMIC_STATE_VIEWPORT, VK_DYNAMIC_STATE_SCISSOR};
    VkPipelineDynamicStateCreateInfo dynamic = {};
    dynamic.sType = VK_STRUCTURE_TYPE_PIPELINE_DYNAMIC_STATE_CREATE_INFO;
    dynamic.dynamicStateCount = 2;
    dynamic.pDynamicStates = dynamic_states;
    VkGraphicsPipelineCreateInfo info = {};
    info.sType = VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO;
    info.stageCount = 2;
    info.pStages = stages;
    info.pVertexInputState = &vertex_input;
    info.pInputAssemblyState = &assembly;
    info.pViewportState = &viewport;
    info.pRasterizationState = &raster;
    info.pMultisampleState = &multisample;
    info.pColorBlendState = &blend;
    info.pDynamicState = &dynamic;
    info.layout = graphics_layout_;
    info.renderPass = render_pass;
    info.basePipelineIndex = -1;
    if (device_->GetFunctions().vkCreateGraphicsPipelines(device_->GetDevice(), VK_NULL_HANDLE, 1,
                                                          &info, nullptr,
                                                          &graphics_pipeline_) != VK_SUCCESS) {
      graphics_pipeline_ = VK_NULL_HANDLE;
      return false;
    }
    graphics_render_pass_ = render_pass;
    graphics_format_ = format;
    return true;
  }

  // Records the motion search, outside a render pass.
  void Search(VkCommandBuffer cmd, uint32_t slot_index, VkImageView previous, VkImageView current,
              uint32_t width, uint32_t height) {
    const VulkanDevice::Functions& dfn = device_->GetFunctions();
    Slot& slot = slots_[slot_index % kSlots];
    VkDescriptorImageInfo images[2] = {
        {VK_NULL_HANDLE, previous, VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL},
        {VK_NULL_HANDLE, current, VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL}};
    VkWriteDescriptorSet writes[2] = {};
    for (uint32_t i = 0; i < 2; ++i) {
      writes[i].sType = VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET;
      writes[i].dstSet = slot.set;
      writes[i].dstBinding = i;
      writes[i].descriptorCount = 1;
      writes[i].descriptorType = VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER;
      writes[i].pImageInfo = &images[i];
    }
    dfn.vkUpdateDescriptorSets(device_->GetDevice(), 2, writes, 0, nullptr);

    constants_.size[0] = int32_t(width);
    constants_.size[1] = int32_t(height);
    constants_.fine[0] = int32_t((width + 15) / 16);
    constants_.fine[1] = int32_t((height + 15) / 16);
    constants_.coarse[0] = int32_t((width + 63) / 64);
    constants_.coarse[1] = int32_t((height + 63) / 64);

    // The guest frame was written by an earlier submission of the same queue.
    Barrier(cmd, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, VK_ACCESS_MEMORY_WRITE_BIT,
            VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, VK_ACCESS_SHADER_READ_BIT);
    dfn.vkCmdBindPipeline(cmd, VK_PIPELINE_BIND_POINT_COMPUTE, compute_pipeline_);
    dfn.vkCmdBindDescriptorSets(cmd, VK_PIPELINE_BIND_POINT_COMPUTE, compute_layout_, 0, 1,
                                &slot.set, 0, nullptr);
    for (int level = 0; level < 2; ++level) {
      constants_.level = level;
      dfn.vkCmdPushConstants(cmd, compute_layout_, VK_SHADER_STAGE_COMPUTE_BIT, 0,
                             sizeof(constants_), &constants_);
      const int32_t* grid = level ? constants_.fine : constants_.coarse;
      dfn.vkCmdDispatch(cmd, (grid[0] + 7) / 8, (grid[1] + 7) / 8, 1);
      Barrier(cmd, VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT, VK_ACCESS_SHADER_WRITE_BIT,
              level ? VK_PIPELINE_STAGE_FRAGMENT_SHADER_BIT : VK_PIPELINE_STAGE_COMPUTE_SHADER_BIT,
              VK_ACCESS_SHADER_READ_BIT);
    }
  }

  // Draws the middle frame inside the swapchain render pass; viewport and scissor are set.
  void Draw(VkCommandBuffer cmd, uint32_t slot_index, const void* rectangle, int32_t output_x,
            int32_t output_y, uint32_t output_width, uint32_t output_height) {
    const VulkanDevice::Functions& dfn = device_->GetFunctions();
    MidConstants constants = {
        {output_x, output_y},
        {1.0f / float(output_width), 1.0f / float(output_height)},
        {constants_.size[0], constants_.size[1]},
        {constants_.fine[0], constants_.fine[1]}};
    dfn.vkCmdBindPipeline(cmd, VK_PIPELINE_BIND_POINT_GRAPHICS, graphics_pipeline_);
    dfn.vkCmdBindDescriptorSets(cmd, VK_PIPELINE_BIND_POINT_GRAPHICS, graphics_layout_, 0, 1,
                                &slots_[slot_index % kSlots].set, 0, nullptr);
    dfn.vkCmdPushConstants(cmd, graphics_layout_, VK_SHADER_STAGE_VERTEX_BIT, 0, 16, rectangle);
    dfn.vkCmdPushConstants(cmd, graphics_layout_, VK_SHADER_STAGE_FRAGMENT_BIT, 16,
                           sizeof(constants), &constants);
    dfn.vkCmdDraw(cmd, 4, 1, 0, 0);
  }

 private:
  static constexpr VkDeviceSize kBufferSize = 128 * 72 * 8;

  struct MotionConstants {
    int32_t size[2];
    int32_t fine[2];
    int32_t coarse[2];
    int32_t level;
  };
  struct MidConstants {
    int32_t output_offset[2];
    float output_size_inv[2];
    int32_t size[2];
    int32_t fine[2];
  };
  struct Slot {
    VkDescriptorSet set = VK_NULL_HANDLE;
    VkBuffer buffer[2] = {};
    VkDeviceMemory memory[2] = {};
  };

  VkShaderModule CreateModule(const uint32_t* code, size_t size) {
    VkShaderModuleCreateInfo info = {};
    info.sType = VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO;
    info.codeSize = size;
    info.pCode = code;
    VkShaderModule module = VK_NULL_HANDLE;
    device_->GetFunctions().vkCreateShaderModule(device_->GetDevice(), &info, nullptr, &module);
    return module;
  }

  void Barrier(VkCommandBuffer cmd, VkPipelineStageFlags from, VkAccessFlags from_access,
               VkPipelineStageFlags to, VkAccessFlags to_access) {
    VkMemoryBarrier barrier = {};
    barrier.sType = VK_STRUCTURE_TYPE_MEMORY_BARRIER;
    barrier.srcAccessMask = from_access;
    barrier.dstAccessMask = to_access;
    device_->GetFunctions().vkCmdPipelineBarrier(cmd, from, to, 0, 1, &barrier, 0, nullptr, 0,
                                                 nullptr);
  }

  const VulkanDevice* device_ = nullptr;
  VkShaderModule vertex_shader_ = VK_NULL_HANDLE;
  VkShaderModule motion_module_ = VK_NULL_HANDLE;
  VkShaderModule mid_module_ = VK_NULL_HANDLE;
  VkDescriptorSetLayout set_layout_ = VK_NULL_HANDLE;
  VkPipelineLayout compute_layout_ = VK_NULL_HANDLE;
  VkPipelineLayout graphics_layout_ = VK_NULL_HANDLE;
  VkPipeline compute_pipeline_ = VK_NULL_HANDLE;
  VkPipeline graphics_pipeline_ = VK_NULL_HANDLE;
  VkRenderPass graphics_render_pass_ = VK_NULL_HANDLE;
  VkFormat graphics_format_ = VK_FORMAT_UNDEFINED;
  VkDescriptorPool pool_ = VK_NULL_HANDLE;
  Slot slots_[kSlots];
  MotionConstants constants_ = {};
  bool ready_ = false;
};

}  // namespace vulkan
}  // namespace gpu
}  // namespace rex
