"""Hand every translated shader to the app's fc3_metal_check, see metalcheck/metalcheck.mm."""
from pathlib import Path
import sys

path = Path(sys.argv[1]) / "src/gpu/xenos/vulkan/shader.cpp"
text = path.read_text()
old = "  VkShaderModuleCreateInfo shader_module_create_info;\n"
start = text.find("VulkanShader::VulkanTranslation::GetOrCreateShaderModule()")
at = text.find(old, start)
if start < 0 or at < 0:
    sys.exit("metalcheck.py: shader module creation not found")
text = text[:at] + """  static const auto check =
      reinterpret_cast<void (*)(const void*, size_t)>(dlsym(RTLD_DEFAULT, "fc3_metal_check"));
  if (check) {
    check(GetTranslatedBinary().data(), GetTranslatedBinary().size());
  }
""" + text[at:]
first = text.index("#include")
path.write_text(text[:first] + "#include <dlfcn.h>\n" + text[first:])
