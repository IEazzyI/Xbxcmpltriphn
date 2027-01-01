// First step towards drawing with Metal directly: does every shader the game uses turn into Metal
// without MoltenVK? With FC3_METALCHECK=1 each translated shader is also converted by spirv2air
// and loaded by Metal on a background queue. The picture is still drawn as before.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <string>
#include <vector>

#include "spirv2air.h"

namespace {

// Only touched on the queue.
unsigned tried = 0, converted = 0, loaded = 0;
std::map<std::string, unsigned> failures;

void Fail(const char* stage, const std::string& why) {
  const std::string key = std::string(stage) + ": " + why.substr(0, 200);
  if (++failures[key] == 1 && failures.size() <= 40) {
    fprintf(stderr, "FC3_METAL fail %s\n", key.c_str());
  }
}

// The shaders ask to keep signed zeros, infinities and NaNs exactly (SPIR-V float-controls
// capabilities 4464 to 4468 and their execution modes), which the converter does not take. The request is dropped for this check;
// a real Metal renderer would not ask for it in the first place.
std::vector<uint32_t> WithoutFloatControls(const std::vector<uint32_t>& words) {
  constexpr uint32_t kHeader = 5, kExtension = 10, kExecutionMode = 16, kCapability = 17;
  if (words.size() <= kHeader) return words;
  std::vector<uint32_t> kept(words.begin(), words.begin() + kHeader);
  for (size_t at = kHeader; at < words.size();) {
    const uint32_t length = words[at] >> 16, opcode = words[at] & 0xFFFF;
    if (!length || at + length > words.size()) return words;
    const bool dropped =
        (opcode == kCapability && length == 2 && words[at + 1] >= 4464 && words[at + 1] <= 4468) ||
        (opcode == kExecutionMode && length >= 3 && words[at + 2] >= 4459 && words[at + 2] <= 4463) ||
        (opcode == kExtension &&
         strncmp(reinterpret_cast<const char*>(&words[at + 1]), "SPV_KHR_float_controls",
                 (length - 1) * sizeof(uint32_t)) == 0);
    if (!dropped) kept.insert(kept.end(), words.begin() + at, words.begin() + at + length);
    at += length;
  }
  return kept;
}

void Check(id<MTLDevice> device, const std::vector<uint32_t>& words) {
  ++tried;
  spirv2air::Options options;
  options.platform = spirv2air::Platform::IOS;
  const std::vector<uint32_t> plain = WithoutFloatControls(words);
  const spirv2air::Result result = spirv2air::translate(plain.data(), plain.size(), options);
  if (!result.ok()) {
    Fail("convert", result.error);
    return;
  }
  ++converted;
  dispatch_data_t data = dispatch_data_create(result.metallib.data(), result.metallib.size(), nil,
                                              DISPATCH_DATA_DESTRUCTOR_DEFAULT);
  NSError* error = nil;
  id<MTLLibrary> library = [device newLibraryWithData:data error:&error];
  if (!library) {
    Fail("load", error.localizedDescription.UTF8String ?: "unknown");
    return;
  }
  if (![library newFunctionWithName:@"main"]) {
    Fail("load", "no function");
    return;
  }
  ++loaded;
}

}  // namespace

extern "C" __attribute__((visibility("default"), used)) void fc3_metal_check(const void* code,
                                                                             size_t size) {
  const char* chosen = getenv("FC3_METALCHECK");
  if (!chosen || chosen[0] != '1') return;
  static dispatch_queue_t queue;
  static id<MTLDevice> device;
  static dispatch_once_t once;
  dispatch_once(&once, ^{
    queue = dispatch_queue_create(
        "fc3.metalcheck",
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    device = MTLCreateSystemDefaultDevice();
    fprintf(stderr, "FC3_METAL start %s\n",
            NSProcessInfo.processInfo.operatingSystemVersionString.UTF8String);
  });
  std::vector<uint32_t> words(size / sizeof(uint32_t));
  memcpy(words.data(), code, words.size() * sizeof(uint32_t));
  dispatch_async(queue, ^{
    @autoreleasepool {
      Check(device, words);
    }
    if (tried % 10 == 0) {
      fprintf(stderr, "FC3_METAL shaders=%u converted=%u loaded=%u kinds_of_failure=%zu\n", tried,
              converted, loaded, failures.size());
    }
  });
}
