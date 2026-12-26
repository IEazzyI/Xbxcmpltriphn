"""Frame generation x2 (switched on at run time by FC3_FRAMEGEN=1).

For every new frame of the game the presenter shows first a frame made half way between
the previous one and the new one, then the new one half a frame interval later
(VK_GOOGLE_display_timing). Also counts frames for the on-screen monitor.
"""
import shutil
import sys
from pathlib import Path

sdk = Path(sys.argv[1])
here = Path(__file__).parent
host = sdk / "src/gpu/xenos/host/vulkan"
(host / "framegen").mkdir(exist_ok=True)
for name in ("framegen.h", "mid_spv.h", "motion_spv.h"):
    shutil.copy(here / "framegen" / name, host / "framegen" / name)


def edit(path, old, new):
    path = Path(path)
    text = path.read_text()
    if text.count(old) != 1:
        raise SystemExit(f"framegen: {path.name}: expected one of {old!r}, got {text.count(old)}")
    path.write_text(text.replace(old, new))


def find(name):
    found = [p for p in sdk.rglob(name) if "framegen" not in p.parts]
    if len(found) != 1:
        raise SystemExit(f"framegen: {name}: {found}")
    return found[0]


device_h = find("vulkan_device.h")
edit(device_h, "bool ext_KHR_swapchain = false;",
     "bool ext_KHR_swapchain = false;\n    bool ext_GOOGLE_display_timing = false;")
edit(host / "vulkan_device.cpp", "  REX_VK_STRUCT_PROMOTED_EXTENSION(KHR_dedicated_allocation, 1, 1)\n",
     "  REX_VK_STRUCT_EXTENSION(GOOGLE_display_timing)\n"
     "  REX_VK_STRUCT_PROMOTED_EXTENSION(KHR_dedicated_allocation, 1, 1)\n")

header = find("vulkan_presenter.h")
edit(header, "class VulkanPresenter final : public Presenter {",
     "}  // namespace vulkan\n}  // namespace gpu\n}  // namespace rex\n"
     '#include "gpu/xenos/host/vulkan/framegen/framegen.h"\n'
     "namespace rex {\nnamespace gpu {\nnamespace vulkan {\n\n"
     "class VulkanPresenter final : public Presenter {")
edit(header, "  /** Touched only by painting, surface connect and disconnect, and presenter init and shutdown. */\n",
     """  PaintResult PaintFrame(bool execute_ui_drawers);
  Framegen framegen_;
  bool framegen_on_ = false;
  bool framegen_mid_ = false;
  std::atomic<u64> framegen_refreshes_{0};
  u64 framegen_painted_ = 0;
  u64 framegen_last_frame_ = 0;
  u64 framegen_interval_ = 0;
  u64 framegen_present_at_ = 0;
  u64 framegen_next_free_ = 0;
  std::shared_ptr<GuestOutputImage> framegen_previous_;
  std::shared_ptr<GuestOutputImage> framegen_refs_[Framegen::kSlots][2];

  /** Touched only by painting, surface connect and disconnect, and presenter init and shutdown. */
""")
if "#include <atomic>" not in header.read_text():
    edit(header, "#include <memory>", "#include <atomic>\n#include <memory>")

source = host / "vulkan_presenter.cpp"
edit(source, "VulkanPresenter::~VulkanPresenter() {",
     "}  // namespace vulkan\n}  // namespace gpu\n}  // namespace rex\n\n"
     "// Read by the on-screen monitor: [0] frames drawn by the game, [1] frames generated.\n"
     'extern "C" __attribute__((visibility("default"), used)) std::atomic<uint64_t> fc3_frames[2] = {};\n\n'
     "namespace rex {\nnamespace gpu {\nnamespace vulkan {\n\n"
     "VulkanPresenter::~VulkanPresenter() {")
edit(source, "  guest_output_image_refresher_submission_tracker_.Shutdown();\n\n  const VulkanDevice::Functions& dfn",
     "  guest_output_image_refresher_submission_tracker_.Shutdown();\n  framegen_.Destroy();\n\n"
     "  const VulkanDevice::Functions& dfn")
edit(source, "  return refresher_succeeded;\n}",
     """  if (refresher_succeeded) {
    fc3_frames[0].fetch_add(1, std::memory_order_relaxed);
    framegen_refreshes_.fetch_add(1, std::memory_order_release);
  }
  return refresher_succeeded;
}""")

edit(source, "Presenter::PaintResult VulkanPresenter::DriverPaintAndPresent(bool execute_ui_drawers) {",
     """Presenter::PaintResult VulkanPresenter::DriverPaintAndPresent(bool execute_ui_drawers) {
  if (!framegen_on_) {
    return PaintFrame(execute_ui_drawers);
  }
  framegen_mid_ = false;
  framegen_present_at_ = 0;
  const u64 refreshes = framegen_refreshes_.load(std::memory_order_acquire);
  if (refreshes == framegen_painted_) {
    return PaintFrame(execute_ui_drawers);
  }
  framegen_painted_ = refreshes;
  const u64 now = Framegen::Now();
  const u64 interval = now - framegen_last_frame_;
  framegen_last_frame_ = now;
  if (interval > 100000000ull || !framegen_previous_) {
    // Loading screens and the first frame: nothing to interpolate from.
    framegen_interval_ = 0;
    return PaintFrame(execute_ui_drawers);
  }
  framegen_interval_ = framegen_interval_ ? (framegen_interval_ * 3 + interval) / 4 : interval;
  // Two pictures must fit between two frames of the game. On a 60 Hz screen a game running
  // faster than about 33 fps would only be slowed down by a generated frame.
  static const u64 refresh_hz = [] {
    const char* value = std::getenv("FC3_HZ");
    return static_cast<u64>(value && std::atoi(value) > 0 ? std::atoi(value) : 60);
  }();
  if (framegen_interval_ * refresh_hz < 1750000000ull) {
    framegen_next_free_ = 0;
    return PaintFrame(execute_ui_drawers);
  }
  framegen_present_at_ = std::max(now, framegen_next_free_);
  framegen_mid_ = true;
  PaintResult result = PaintFrame(execute_ui_drawers);
  framegen_mid_ = false;
  if (result != PaintResult::kPresented && result != PaintResult::kPresentedSuboptimal) {
    return result;
  }
  framegen_present_at_ += std::min<u64>(framegen_interval_ / 2, 40000000ull);
  result = PaintFrame(execute_ui_drawers);
  framegen_next_free_ = framegen_present_at_ + 4000000ull;
  return result;
}

Presenter::PaintResult VulkanPresenter::PaintFrame(bool execute_ui_drawers) {""")

edit(source, """        i32 effect_rect_y = guest_output_flow.output_y;
        dfn.vkCmdBeginRenderPass(""",
     """        i32 effect_rect_y = guest_output_flow.output_y;
        bool framegen_draw = false;
        const u32 framegen_slot =
            static_cast<u32>(current_paint_submission_index % Framegen::kSlots);
        if (framegen_mid_ && framegen_previous_ && framegen_previous_ != guest_output_image &&
            framegen_previous_->GetExtent().width == guest_output_image->GetExtent().width &&
            framegen_previous_->GetExtent().height == guest_output_image->GetExtent().height) {
          if (framegen_.has_pipeline() &&
              framegen_.pipeline_format() != paint_context_.swapchain_render_pass_format) {
            paint_context_.submission_tracker.AwaitSubmissionCompletion(
                current_paint_submission_index - 1);
            framegen_.DestroyPipeline();
          }
          if (framegen_.has_pipeline() ||
              framegen_.CreatePipeline(paint_context_.swapchain_render_pass,
                                       paint_context_.swapchain_render_pass_format)) {
            framegen_refs_[framegen_slot][0] = framegen_previous_;
            framegen_refs_[framegen_slot][1] = guest_output_image;
            framegen_.Search(draw_command_buffer, framegen_slot, framegen_previous_->GetView(),
                             guest_output_image->GetView(), guest_output_image->GetExtent().width,
                             guest_output_image->GetExtent().height);
            framegen_draw = true;
            fc3_frames[1].fetch_add(1, std::memory_order_relaxed);
          }
        }
        dfn.vkCmdBeginRenderPass(""")
edit(source, """        dfn.vkCmdDraw(draw_command_buffer, 4, 1, 0, 0);

        if (swapchain_image_clear_needed""",
     """        if (framegen_draw) {
          framegen_.Draw(draw_command_buffer, framegen_slot, &effect_rect_constants, effect_rect_x,
                         effect_rect_y, effect_rect_size.first, effect_rect_size.second);
        } else {
          dfn.vkCmdDraw(draw_command_buffer, 4, 1, 0, 0);
        }

        if (swapchain_image_clear_needed""")
edit(source, "  // Done after the paint tracker waits so the completed submission value is the most current.\n",
     """  if (framegen_on_ && !framegen_mid_) {
    framegen_previous_ = guest_output_image;
  }

  // Done after the paint tracker waits so the completed submission value is the most current.
""")
edit(source, "  present_info.pResults = nullptr;\n  VkResult present_result;",
     """  present_info.pResults = nullptr;
  VkPresentTimeGOOGLE present_time = {0, framegen_present_at_};
  VkPresentTimesInfoGOOGLE present_times = {VK_STRUCTURE_TYPE_PRESENT_TIMES_INFO_GOOGLE, nullptr, 1,
                                            &present_time};
  if (framegen_on_ && framegen_present_at_) {
    present_info.pNext = &present_times;
  }
  VkResult present_result;""")

# Set up once everything the paint pipelines need exists.
text = source.read_text()
start = text.index("bool VulkanPresenter::InitializeSurfaceIndependent() {")
end = text.index("\n}\n", start)
body = text[start:end]
tail = "\n  return InitializeCommonSurfaceIndependent();"
if tail not in body:
    tail = "\n  return true;"
at = start + body.rindex(tail)
text = text[:at] + """
  if (Framegen::Requested()) {
    framegen_on_ =
        vulkan_device_->GetExtensions().ext_GOOGLE_display_timing &&
        framegen_.Initialize(
            vulkan_device_,
            ui_samplers_->GetSamplers()[UISamplerSet::kSamplerIndexLinearClampToEdge],
            guest_output_paint_vs_);
    REXUI_WARN("FC3_FRAMEGEN {}", framegen_on_ ? "on" : "unavailable");
  }""" + text[at:]
source.write_text(text)
print("framegen: ok")
