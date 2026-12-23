"""Put FC3_WAIT_FOR_GPU() in front of every place the SDK sends work to the GPU."""
from pathlib import Path
import re
import shutil
import sys

gpu = Path(sys.argv[1]) / "src/gpu/xenos"
shutil.copy(Path(__file__).with_name("gpu_gate.h"), gpu / "gpu_gate.h")

# (file, pattern of the line that starts a submission, how many such lines exist)
targets = [
    ("vulkan/command_processor.cpp", r"Queue::Acquisition queue_acquisition =", 2),
    ("host/vulkan/vulkan_presenter.cpp", r"Queue::Acquisition queue_acquisition =", 4),
    ("host/vulkan/vulkan_presenter.cpp", r"VkResult acquire_result =", 1),
]
for name, pattern, expected in targets:
    path = gpu / name
    lines = path.read_text().split("\n")
    hits = [i for i, line in enumerate(lines) if re.search(pattern, line)]
    if len(hits) != expected:
        sys.exit(f"{name}: expected {expected} of '{pattern}', found {len(hits)}")
    for i in reversed(hits):
        indent = lines[i][: len(lines[i]) - len(lines[i].lstrip())]
        lines.insert(i, f"{indent}FC3_WAIT_FOR_GPU();")
    if not any('"gpu/xenos/gpu_gate.h"' in line for line in lines):
        first = next(i for i, line in enumerate(lines) if line.startswith("#include <rex/"))
        lines.insert(first, '#include "gpu/xenos/gpu_gate.h"')
    path.write_text("\n".join(lines))
