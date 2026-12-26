"""Test switch: a 720 pixel high swap chain (FC3_SWAP720=1), so the screen is not upscaled twice."""
import sys
from pathlib import Path

source = Path(sys.argv[1]) / "src/gpu/xenos/host/vulkan/vulkan_presenter.cpp"
text = source.read_text()
old = "  swapchain_create_info.imageExtent = image_extent;\n"
if text.count(old) != 1:
    raise SystemExit(f"swapsize: expected one {old!r}")
new = """  if (const char* low = std::getenv("FC3_SWAP720");
      low && low[0] == '1' && image_extent.height > 720) {
    image_extent.width = static_cast<u32>(u64(image_extent.width) * 720 / image_extent.height);
    image_extent.height = 720;
  }
""" + old
source.write_text(text.replace(old, new))
print("swapsize: ok")
