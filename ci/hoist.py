"""Upload guest memory ahead of the frame's drawing instead of in the middle of a render pass.

A copy cannot be recorded inside a render pass, and on a tile based GPU closing and reopening one
is costly. An upload whose pages nothing has read earlier in the same submission gives the same
result when it runs before everything else, so it goes into a second command list that is executed
first. FC3_HOIST=1 turns this on.
"""
from pathlib import Path
import sys

xenos = Path(sys.argv[1]) / "src/gpu/xenos"


def edit(name, old, new):
    path = xenos / name
    text = path.read_text()
    if text.count(old) != 1:
        sys.exit(f"hoist.py: {name}: expected one '{old}', found {text.count(old)}")
    path.write_text(text.replace(old, new))


# Which pages have been asked for since the submission began.
edit("shared_memory.h", "  bool RequestRange(u32 start, u32 length);\n",
     """  bool RequestRange(u32 start, u32 length);

 public:
  void ForgetRequests() { requested_.assign(requested_.size(), 0); }

 protected:
  bool RequestedBefore(u32 page_first, u32 page_count) const {
    for (u32 page = page_first; page < page_first + page_count; ++page) {
      if ((page >> 6) < requested_.size() && (requested_[page >> 6] >> (page & 63)) & 1) {
        return true;
      }
    }
    return false;
  }
  std::vector<u64> requested_;

 public:
""")
edit("shared_memory.cpp", """  if (upload_ranges_.empty()) {
    return true;
  }

  return UploadRanges(upload_ranges_);
}
""", """  const bool uploaded = upload_ranges_.empty() || UploadRanges(upload_ranges_);

  // Only now, so that this request's own upload does not count as an earlier read.
  for (size_t i = 0; i < merged_count; ++i) {
    const u32 page_last = (merged[i].first + merged[i].second - 1) >> page_size_log2_;
    if ((page_last >> 6) >= requested_.size()) {
      requested_.resize((page_last >> 6) + 1);
    }
    for (u32 page = merged[i].first >> page_size_log2_; page <= page_last; ++page) {
      requested_[page >> 6] |= u64(1) << (page & 63);
    }
  }
  return uploaded;
}
""")

header = "vulkan/command_processor.h"
edit(header, "  void EndRenderPass(const char* file",
     """  // The command list executed before everything else in the submission.
  DeferredCommandBuffer& GetEarlyCommandBuffer();

  void EndRenderPass(const char* file""")
edit(header, "  DeferredCommandBuffer deferred_command_buffer_;\n",
     """  DeferredCommandBuffer deferred_command_buffer_;
  DeferredCommandBuffer early_command_buffer_;
  bool early_command_buffer_used_ = false;
""")

source = "vulkan/command_processor.cpp"
edit(source, "      deferred_command_buffer_(*this),\n",
     "      deferred_command_buffer_(*this),\n      early_command_buffer_(*this),\n")
edit(source, "    deferred_command_buffer_.Reset();\n\n    dynamic_viewport_update_needed_ = true;\n",
     """    deferred_command_buffer_.Reset();
    early_command_buffer_.Reset();
    early_command_buffer_used_ = false;
    shared_memory_->ForgetRequests();
    // Every vertex buffer is asked for again, so that it counts as read in this submission.
    vertex_buffers_in_sync_[0] = 0;
    vertex_buffers_in_sync_[1] = 0;

    dynamic_viewport_update_needed_ = true;
""")
edit(source, "    deferred_command_buffer_.Execute(command_buffer.buffer);\n",
     """    if (early_command_buffer_used_) {
      // Everything after may read what was copied.
      VkMemoryBarrier after = {VK_STRUCTURE_TYPE_MEMORY_BARRIER, nullptr,
                               VK_ACCESS_TRANSFER_WRITE_BIT,
                               VK_ACCESS_MEMORY_READ_BIT | VK_ACCESS_MEMORY_WRITE_BIT};
      early_command_buffer_.CmdVkPipelineBarrier(VK_PIPELINE_STAGE_TRANSFER_BIT,
                                                 VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, 0, 1, &after,
                                                 0, nullptr, 0, nullptr);
      early_command_buffer_.Execute(command_buffer.buffer);
    }
    deferred_command_buffer_.Execute(command_buffer.buffer);
""")
edit(source, "void VulkanCommandProcessor::EndRenderPass(const char* file, int line) {\n",
     """DeferredCommandBuffer& VulkanCommandProcessor::GetEarlyCommandBuffer() {
  if (!early_command_buffer_used_) {
    early_command_buffer_used_ = true;
    // Earlier submissions may still be reading the destination.
    VkMemoryBarrier before = {VK_STRUCTURE_TYPE_MEMORY_BARRIER, nullptr,
                              VK_ACCESS_MEMORY_WRITE_BIT, VK_ACCESS_TRANSFER_WRITE_BIT};
    early_command_buffer_.CmdVkPipelineBarrier(VK_PIPELINE_STAGE_ALL_COMMANDS_BIT,
                                               VK_PIPELINE_STAGE_TRANSFER_BIT, 0, 1, &before, 0,
                                               nullptr, 0, nullptr);
  }
  return early_command_buffer_;
}

void VulkanCommandProcessor::EndRenderPass(const char* file, int line) {
""")

memory = "vulkan/shared_memory.cpp"
edit(memory, """  // The ranges are sorted, so front and back bound the barrier.
  Use(Usage::kTransferDestination,
      std::make_pair(upload_page_ranges.front().first << GetPageSizeLog2(),
                     (upload_page_ranges.back().first + upload_page_ranges.back().second -
                      upload_page_ranges.front().first)
                         << GetPageSizeLog2()));
  command_processor_.SubmitBarriers(true);
  DeferredCommandBuffer& command_buffer = command_processor_.GetDeferredCommandBuffer();
""", """  static const bool hoist = [] {
    const char* chosen = std::getenv("FC3_HOIST");
    return chosen && chosen[0] == '1';
  }();
  bool early = hoist;
  for (const auto& range : upload_page_ranges) {
    early = early && !RequestedBefore(range.first, range.second);
  }
  static u32 early_count = 0, inline_count = 0;
  ++(early ? early_count : inline_count);
  if ((early_count + inline_count) % 5000 == 0) {
    REXGPU_INFO("FC3_HOIST early={} inline={}", early_count, inline_count);
  }
  if (!early) {
    // The ranges are sorted, so front and back bound the barrier.
    Use(Usage::kTransferDestination,
        std::make_pair(upload_page_ranges.front().first << GetPageSizeLog2(),
                       (upload_page_ranges.back().first + upload_page_ranges.back().second -
                        upload_page_ranges.front().first)
                           << GetPageSizeLog2()));
    command_processor_.SubmitBarriers(true);
  }
  DeferredCommandBuffer& command_buffer = early ? command_processor_.GetEarlyCommandBuffer()
                                                : command_processor_.GetDeferredCommandBuffer();
""")
edit(memory, "#include <rex/assert.h>\n", "#include <cstdlib>\n\n#include <rex/assert.h>\n")
