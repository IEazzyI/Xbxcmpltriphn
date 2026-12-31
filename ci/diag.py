"""Counters for where a frame's render passes break and why textures are decoded again."""
from pathlib import Path
import sys

xenos = Path(sys.argv[1]) / "src/gpu/xenos"


def edit(name, old, new):
    path = xenos / name
    text = path.read_text()
    if text.count(old) != 1:
        sys.exit(f"diag.py: {name}: expected one '{old}', found {text.count(old)}")
    path.write_text(text.replace(old, new))


# Every caller of the two functions that close a render pass names itself.
header = "vulkan/command_processor.h"
edit(header, "bool SubmitBarriers(bool force_end_render_pass);",
     "bool SubmitBarriers(bool force_end_render_pass, const char* file = __builtin_FILE(),\n"
     "                      int line = __builtin_LINE());")
edit(header, "void EndRenderPass();",
     "void EndRenderPass(const char* file = __builtin_FILE(), int line = __builtin_LINE());")

source = "vulkan/command_processor.cpp"
edit(source, "bool VulkanCommandProcessor::SubmitBarriers(bool force_end_render_pass) {\n",
     """bool VulkanCommandProcessor::SubmitBarriers(bool force_end_render_pass, const char* file,
                                             int line) {
""")
edit(source, """    if (force_end_render_pass) {
      EndRenderPass();
    }
    return false;
  }
  EndRenderPass();
""", """    if (force_end_render_pass) {
      EndRenderPass(file, line);
    }
    return false;
  }
  EndRenderPass(file, line);
""")
edit(source, """void VulkanCommandProcessor::EndRenderPass() {
  REX_ASSERT(submission_open_);
  if (!in_render_pass_) {
    return;
  }
""", """void VulkanCommandProcessor::EndRenderPass(const char* file, int line) {
  REX_ASSERT(submission_open_);
  if (!in_render_pass_) {
    return;
  }
  {
    // Who closed the pass, summed over 300 closings' worth of the GPU thread's work.
    static std::map<std::pair<std::string_view, int>, u32> breaks;
    static u32 total = 0;
    ++breaks[{file, line}];
    if (++total == 30000) {
      for (const auto& [where, count] : breaks) {
        const size_t slash = where.first.rfind('/');
        REXGPU_INFO("FC3_BREAK {}:{} {}", where.first.substr(slash + 1), where.second, count);
      }
      breaks.clear();
      total = 0;
    }
  }
""")
edit(source, "#include <rex/assert.h>\n", "#include <map>\n#include <string_view>\n\n#include <rex/assert.h>\n")

cache = "pipeline/texture/cache.cpp"
edit(cache, """    unchanged &= hash != 0 && hash == hashes[i];
    hashes[i] = hash;
  }
""", """    unchanged &= hash != 0 && hash == hashes[i];
    // Why this part cannot be skipped: GPU data, never decoded, or new contents.
    static u32 gpu = 0, first = 0, changed = 0, total = 0;
    static u64 gpu_kb = 0, first_kb = 0, changed_kb = 0;
    if (!hash) {
      ++gpu, gpu_kb += part_size[i] >> 10;
    } else if (!hashes[i]) {
      ++first, first_kb += part_size[i] >> 10;
    } else if (hash != hashes[i]) {
      ++changed, changed_kb += part_size[i] >> 10;
    }
    if (++total % 2000 == 0) {
      REXGPU_INFO("FC3_TEXWHY of={} gpu={}/{}KB first={}/{}KB changed={}/{}KB format={} {}x{}", total,
                  gpu, gpu_kb, first, first_kb, changed, changed_kb, u32(texture_key.format),
                  texture_key.GetWidth(), texture_key.GetHeight());
    }
    hashes[i] = hash;
  }
""")

# Whether the console's compressed textures are sampled as they are or unpacked to plain pixels.
edit("vulkan/texture_cache.cpp", "  // These formats have no signed sampling path.\n",
     """  REXGPU_INFO("FC3_BC dxt1={} dxt23={} dxt45={} dxn={}", host_format_dxt1.format_unsigned.block_compressed,
              host_format_dxt2_3.format_unsigned.block_compressed,
              host_format_dxt4_5.format_unsigned.block_compressed,
              host_format_dxn.format_unsigned.block_compressed);
  // These formats have no signed sampling path.
""")

# Whether the game draws the picture in strips (the console's predicated tiling), which would mean
# the same objects are drawn once per strip: draws counted by the selected strips.
edit("command_processor.cpp", "  if (packet & 1) {\n    bool any_pass",
     """  if (opcode == PM4_DRAW_INDX || opcode == PM4_DRAW_INDX_2 || opcode == PM4_XE_SWAP) {
    static u64 select[16] = {};
    static u32 seen[16] = {};
    static u32 used = 0, frames = 0;
    if (opcode == PM4_XE_SWAP) {
      if (++frames == 600) {
        for (u32 i = 0; i < used; ++i) {
          REXGPU_INFO("FC3_BIN select={:016X} draws_per_frame={}", select[i], seen[i] / frames);
        }
        used = frames = 0;
      }
    } else if (!(packet & 1) || (bin_select_ & bin_mask_) != 0) {
      u32 i = 0;
      while (i < used && select[i] != bin_select_) {
        ++i;
      }
      if (i < 16) {
        if (i == used) {
          select[used] = bin_select_;
          seen[used++] = 0;
        }
        ++seen[i];
      }
    }
  }

  if (packet & 1) {
    bool any_pass""")
