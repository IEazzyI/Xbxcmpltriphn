"""Do not make the tile GPU load and store rows that nothing draws to.

The render targets are as tall as the console's memory allows (1024 rows or more for a 720 row
picture), and every render pass covered all of them. A pass of the game's draws now covers only
down to the lowest scissor seen for its framebuffer; rasterization cannot go below the scissor.
Passes that move data between render targets still cover everything. FC3_AREA=0 turns this off.
"""
from pathlib import Path
import sys

vulkan = Path(sys.argv[1]) / "src/gpu/xenos/vulkan"


def edit(name, old, new, count=1):
    path = vulkan / name
    text = path.read_text()
    if text.count(old) != count:
        sys.exit(f"area.py: {name}: expected {count} of '{old}', found {text.count(old)}")
    path.write_text(text.replace(old, new))


edit("render_target_cache.h", "    VkExtent2D host_extent{};\n",
     "    VkExtent2D host_extent{};\n"
     "    // The lowest row any draw has reached, so a pass is not restarted over and over.\n"
     "    mutable u32 drawn_height = 0;\n")
edit("command_processor.h", "  bool in_render_pass_ = false;\n",
     "  bool in_render_pass_ = false;\n  // Rows covered by the render pass in progress.\n"
     "  u32 pass_height_ = 0;\n")

source = "command_processor.cpp"
# The draws' own render pass.
edit(source, """  SubmitBarriers(false);
  const gpu::vulkan::VulkanDevice* vulkan_device = GetVulkanDevice();
  bool use_dynamic_rendering = GetVulkanSettings().dynamic_rendering.Get() &&
                               vulkan_device->GetProperties().dynamicRendering;

  if (use_dynamic_rendering) {
    if (in_render_pass_ && current_framebuffer_ == framebuffer &&
        current_render_pass_ == VK_NULL_HANDLE && current_transfer_dest_view_ == VK_NULL_HANDLE) {
      return;
    }
  } else {
    if (current_render_pass_ == render_pass && current_framebuffer_ == framebuffer) {
      return;
    }
  }
""", """  SubmitBarriers(false);
  const gpu::vulkan::VulkanDevice* vulkan_device = GetVulkanDevice();
  bool use_dynamic_rendering = GetVulkanSettings().dynamic_rendering.Get() &&
                               vulkan_device->GetProperties().dynamicRendering;

  static const bool trim = [] {
    const char* chosen = std::getenv("FC3_AREA");
    return !chosen || chosen[0] != '0';
  }();
  u32 height = framebuffer->host_extent.height;
  if (trim) {
    // The scissor of the draw about to be recorded, in whole tiles.
    const u32 bottom =
        u32(std::max(dynamic_scissor_.offset.y, 0)) + dynamic_scissor_.extent.height;
    framebuffer->drawn_height = std::max(framebuffer->drawn_height, (bottom + 31) & ~u32(31));
    height = std::clamp(framebuffer->drawn_height, std::min(32u, height), height);
    static u64 covered = 0, whole = 0;
    static u32 passes = 0;
    if (!(in_render_pass_ && current_framebuffer_ == framebuffer && pass_height_ >= height)) {
      covered += height;
      whole += framebuffer->host_extent.height;
      if (++passes % 20000 == 0) {
        REXGPU_INFO("FC3_AREA rows={}% of whole, last {} of {}", covered * 100 / whole, height,
                    framebuffer->host_extent.height);
        covered = whole = 0;
      }
    }
  }

  if (use_dynamic_rendering) {
    if (in_render_pass_ && current_framebuffer_ == framebuffer && pass_height_ >= height &&
        current_render_pass_ == VK_NULL_HANDLE && current_transfer_dest_view_ == VK_NULL_HANDLE) {
      return;
    }
  } else {
    if (current_render_pass_ == render_pass && current_framebuffer_ == framebuffer &&
        pass_height_ >= height) {
      return;
    }
  }
""")
# The pass that moves data between render targets must not be taken over at a lower height.
edit(source, """    if (current_render_pass_ == render_pass && current_framebuffer_ == framebuffer) {
      return;
    }
  }
""", """    if (current_render_pass_ == render_pass && current_framebuffer_ == framebuffer &&
        pass_height_ >= framebuffer->host_extent.height) {
      return;
    }
  }
""")
text = (vulkan / source).read_text()
start = text.index("void VulkanCommandProcessor::SubmitBarriersAndEnterRenderTargetCacheRenderPass(")
second = text.index("void VulkanCommandProcessor::SubmitBarriersAndEnterRenderTargetCacheRenderPass(",
                    start + 1)
if "VkImageView transfer_dest_view" in text[start:start + 300]:
    sys.exit("area.py: the draws' function is expected first")
end = text.index("\n}\n", second) + 3


def heights(part, height):
    for old, extent in (("rendering_info.renderArea.extent = framebuffer->host_extent;\n",
                         "rendering_info"),
                        ("render_pass_begin_info.renderArea.extent = framebuffer->host_extent;\n",
                         "render_pass_begin_info")):
        if part.count(old) != 1:
            sys.exit(f"area.py: expected one '{old}', found {part.count(old)}")
        part = part.replace(old, old + f"    {extent}.renderArea.extent.height = {height};\n"
                                       f"    pass_height_ = {height};\n")
    return part


(vulkan / source).write_text(text[:start] + heights(text[start:second], "height") +
                             heights(text[second:end], "framebuffer->host_extent.height") +
                             text[end:])
