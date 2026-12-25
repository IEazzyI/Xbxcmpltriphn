"""Let the title's three fixed 1280x720 sizes (sub_8332C600) be changed from a switch folder."""
from pathlib import Path
import re
import sys

generated = Path(sys.argv[1])
start = "DEFINE_REX_FUNC(sub_8332C600) {"
found = [p for p in generated.glob("FarCry3_recomp.*.cpp") if start in p.read_text()]
if len(found) != 1:
    sys.exit(f"lowres.py: expected one sub_8332C600, found {len(found)}")
text = found[0].read_text()
begin = text.index(start)
end = text.index("\n}\n", begin)
body = text[begin:end]
# (register, constant, which pair): 0 engine size, 1 back buffer, 2 viewport.
for register, value, pair in ((10, 1280, 0), (8, 720, 0), (11, 1280, 1), (10, 720, 1),
                              (7, 720, 2), (6, 1280, 2)):
    line = f"ctx.r{register}.s64 = {value};"
    if body.count(line) != 1:
        sys.exit(f"lowres.py: sub_8332C600 changed, not found once: {line}")
    body = body.replace(line, f"ctx.r{register}.s64 = fc3_dimension({pair}, {value});")
declaration = 'extern "C" int fc3_dimension(int pair, int original);\n'
found[0].write_text(text[:begin] + declaration + body + text[end:])
