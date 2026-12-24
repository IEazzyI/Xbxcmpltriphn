"""Do not decode a texture again when the game rewrote its memory page but not the texture itself."""
from pathlib import Path
import sys

xenos = Path(sys.argv[1]) / "src/gpu/xenos"


def edit(name, old, new):
    path = xenos / name
    text = path.read_text()
    if text.count(old) != 1:
        sys.exit(f"texskip.py: {name}: expected one '{old}', found {text.count(old)}")
    path.write_text(text.replace(old, new))


# Memory the GPU wrote differs from what the processor sees, so it can never be compared.
edit("shared_memory.h", "  IPhysicalMemory& GetMemory() const { return physical_memory_; }\n",
     """ public:
  IPhysicalMemory& GetMemory() const { return physical_memory_; }
  bool HasGPUData(u32 start, u32 length) {
    auto lock = AcquireLock();
    const u32 last = (start + length - 1) >> page_size_log2_;
    for (u32 page = start >> page_size_log2_; page <= last; ++page) {
      if (system_page_flags_valid_and_gpu_written_[page >> 6] & (u64(1) << (page & 63))) {
        return true;
      }
    }
    return false;
  }

 protected:
""")

edit("pipeline/texture/cache.h", "    void WatchCallback(bool is_mip);\n",
     """    void WatchCallback(bool is_mip);
    // Hashes of the base and mip data last decoded, 0 when unknown.
    u64 decoded_hash_[2] = {};
""")

cache = "pipeline/texture/cache.cpp"
edit(cache, "#include <rex/assert.h>\n",
     '#include <rex/assert.h>\n#define XXH_INLINE_ALL\n#include <xxhash.h>\n#include "gpu/xenos/physical_memory.h"\n')
edit(cache, """  if (!LoadHostTextureDataFromResidentMemory(texture, pending_load.load_base,
                                             pending_load.load_mips)) {
    return false;
  }
""", """  // The data is resident and write-watched by now, so a later write is noticed again.
  bool unchanged = true;
  u64 hashes[2] = {texture.decoded_hash_[0], texture.decoded_hash_[1]};
  const bool load_part[2] = {pending_load.load_base, pending_load.load_mips};
  const u32 part_start[2] = {u32(texture_key.base_page) << 12, u32(texture_key.mip_page) << 12};
  const u32 part_size[2] = {texture.GetGuestBaseSize(), texture.GetGuestMipsSize()};
  for (u32 i = 0; i < 2; ++i) {
    if (!load_part[i]) {
      continue;
    }
    u64 hash = 0;
    if (!texture_key.scaled_resolve && part_size[i] &&
        !GetSharedMemory().HasGPUData(part_start[i], part_size[i])) {
      const u8* data = GetPhysicalForRead(GetSharedMemory().GetMemory(), part_start[i], part_size[i]);
      if (data) {
        hash = XXH3_64bits(data, part_size[i]) | 1;
      }
    }
    unchanged &= hash != 0 && hash == hashes[i];
    hashes[i] = hash;
  }

  static u32 same = 0, decoded = 0;
  ++(unchanged ? same : decoded);
  if ((same + decoded) % 2000 == 0) {
    REXGPU_INFO("FC3_TEXSKIP unchanged={} decoded={}", same, decoded);
  }

  if (!unchanged) {
    if (!LoadHostTextureDataFromResidentMemory(texture, pending_load.load_base,
                                               pending_load.load_mips)) {
      return false;
    }
    texture.decoded_hash_[0] = hashes[0];
    texture.decoded_hash_[1] = hashes[1];
  }
""")
