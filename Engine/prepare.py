"""Install the software PowerPC backend in the pinned, staged X360iOS tree."""
from pathlib import Path
import re
import shutil
import sys

source, vendor = map(Path, sys.argv[1:])
engine = Path(__file__).resolve().parent
xe = source / "src/xenia"

def edit(path, *changes):
    data = path.read_text()
    for before, after in changes:
        if isinstance(before, tuple):
            start, stop = before
            i = data.index(start)
            j = data.index(stop, i+len(start))
            data = data[:i] + after + data[j:]
        else:
            if before not in data:
                raise ValueError(f"Missing source in {path}: {before}")
            data = data.replace(before, after)
    path.write_text(data)

# No debugger, device pairing or Swift app extensions. The app links only
# portable CPU code. Retain the C++ kernel, XEX loader, VFS, input and Metal.
(source/"cmake/ios/X360iOS.cmake").write_text("")
edit(source/"cmake/ios/App.cmake", ("  xenia-cpu-backend-a64\n", ""))
edit(xe/"emulator.cc",
     ('  auto main_thread = kernel_state_->LaunchModule(module);',
      '''  auto* forge_cpu = static_cast<xe::cpu::backend::NullBackend*>(processor_->backend());
  forge_cpu->SelectTitle(info ? uint32_t(info->title_id) : 0,
                         info ? uint32_t(info->media_id) : 0,
                         info ? module->xex_module()->base_address() : 0,
                         module->entry_point());
  auto main_thread = kernel_state_->LaunchModule(module);'''),
     ('  XELOGI("ResetTitle: stopping title and resetting kernel");',
      '  XELOGI("ResetTitle: stopping title and resetting kernel");\n'
      '  if (processor_ && processor_->backend()) {\n'
      '    static_cast<xe::cpu::backend::NullBackend*>(processor_->backend())->RequestStop();\n'
      '  }'),
     ('  XELOGI("Emulator::Shutdown: starting teardown");',
      '  XELOGI("Emulator::Shutdown: starting teardown");\n'
      '  if (processor_ && processor_->backend()) {\n'
      '    static_cast<xe::cpu::backend::NullBackend*>(processor_->backend())->RequestStop();\n'
      '  }'),
     (("  std::unique_ptr<xe::cpu::backend::Backend> backend;",
       '  XELOGI("{}: Initializing Processor...'),
      '  auto backend = std::make_unique<xe::cpu::backend::NullBackend>();\n'
      '  XELOGI("XboxForge-PPC-interpreter");\n\n'))
edit(xe/"app/xenia_main_ios.mm",
     (("  // The JIT tool stops", "  ios_context.set_emulation_pause_callback"), ""))
edit(xe/"cpu/xex_module.cc",
     (("static bool EarlyPrecompilationEnabled() {", "\n}"), "static bool EarlyPrecompilationEnabled() { return false;"))
edit(xe/"emulator.cc",
     ("  if (module->xex_module()) {\n    module->xex_module()->PrecompileDiscoveredFunctions();\n"
      "    module->xex_module()->PrecompileStaticInitializers();\n  }", ""))
edit(xe/"cpu/ppc/ppc_frontend.cc",
     ('#include "xenia/cpu/ppc/ppc_frontend.h"',
      '#include "xenia/cpu/ppc/ppc_frontend.h"\n#include "xenia/cpu/function.h"'),
     (("  auto translator = translator_pool_.Allocate(this);", "\n}"),
      "  if (!function->has_end_address()) function->set_end_address(function->address());\n"
      "  return true;"))
backend = xe/"cpu/backend"
edit(backend/"null_backend.h",
     ('#include "xenia/cpu/backend/backend.h"', '#include "xenia/cpu/backend/backend.h"\n'
      '#include "xenia/cpu/backend/Reservations.hpp"\n#include "xenia/cpu/backend/StaticImage.hpp"\n'
      '#include <map>\n#include <mutex>'),
     (' public:', ' public:\n  using Backend::CreateGuestTrampoline;\n' + (engine/"Callbacks.inc").read_text()),
     ('return "null";', 'return "interpreter";'))
for h in engine.glob("*.hpp"):
    shutil.copyfile(h, backend/h.name)
# A guest spin hint must observe the same scheduling constraints as a
# preemption. In user mode r13 may point at arbitrary guest thread data.
edit(xe/"kernel/guest_scheduler.cc",
     ('    self->kernel_state()->guest_scheduler()->ReleaseCoreInSpinWait(sleep_ns);',
      '''    auto* scheduler = self->kernel_state()->guest_scheduler();
    if (scheduler->freezer() == self || scheduler->shutting_down()) return;
    const bool user = self->user_mode() && self->user_mode()->in_user_code;
    if (!user) {
      auto* ctx = self->thread_state()->context();
      auto* kpcr = ctx->TranslateVirtualGPR<X_KPCR*>(ctx->r[13]);
      if (kpcr->current_irql >= 2) return;
    }
    if (user) self->SaveInterruptedUserCr();
    scheduler->ReleaseCoreInSpinWait(sleep_ns);
    if (user) self->RestoreInterruptedUserCr();'''))
# ResetTitle joins the host mixer before tearing down the guest scheduler.
# A callback may be waiting on a lock owned by the faulted guest. Keep every
# normal wait intact, including the join performed by StopWorker itself.
audio_scope = '#include "xenia/cpu/backend/AudioCallback.hpp"\n'
edit(xe/"apu/audio_system.cc",
     ('#include "xenia/apu/audio_system.h"', audio_scope+'#include "xenia/apu/audio_system.h"'),
     ('      uint64_t args[] = {client_callback_arg};',
      '      forge::AudioCallback callback_scope(worker_running_);\n'
      '      uint64_t args[] = {client_callback_arg};'))
edit(xe/"kernel/xobject.cc",
     ('#include "xenia/kernel/xobject.h"', audio_scope+'#include "xenia/kernel/xobject.h"'),
     ('    if (infinite) {\n      // Infinite host wait,',
      '''    if (infinite && forge::AudioCallback::current()) {
      do {
        if (forge::AudioCallback::cancelled()) {
          WaitExit(kthread, X_STATUS_TIMEOUT);
          return X_STATUS_TIMEOUT;
        }
        result = xe::threading::Wait(wait_handle, alertable != 0, std::chrono::milliseconds(25));
      } while (result == xe::threading::WaitResult::kTimeout);
    } else if (infinite) {
      // Infinite host wait,'''))
edit(xe/"kernel/xboxkrnl/xboxkrnl_rtl.cc",
     ('#include "xenia/base/atomic.h"', audio_scope+'#include "xenia/base/atomic.h"'),
     ('    xeKeWaitForSingleObject(reinterpret_cast<void*>(cs.host_address()), 8, 0, 0,\n'
      '                            nullptr);',
      '    auto result = xeKeWaitForSingleObject(reinterpret_cast<void*>(cs.host_address()), 8, 0, 0,\n'
      '                                          nullptr);\n'
      '    if (result == X_STATUS_TIMEOUT && forge::AudioCallback::cancelled()) return;'))
edit(backend/"null_backend.cc",
     ("namespace xe {", (engine/"Interpreter.inc").read_text()+"\nnamespace xe {"),
     ("  return nullptr;\n}", "  return std::make_unique<InterpretedFunction>(module, address);\n}"))
# IOSJitMemory has no consumers in this build. Leaving its implementation out
# makes an accidental new dependency a link error.
(backend/"jit_memory_ios.cc").write_text("")

ios = xe/"ui/ios"
# Xenith redirects NSSearchPathForDirectoriesInDomains into Documents/Xbox 360.
# Keep that sandbox for engine files, saves and the old games directory. Use
# NSFileManager to expand only the game scan to the real, Files-visible root.
edit(ios/"launcher/ios_game_library_store.mm",
     ("  const std::filesystem::path documents_root = xe_get_ios_documents_path();",
      "  NSURL* host_docs = [NSFileManager.defaultManager URLsForDirectory:NSDocumentDirectory\n"
      "                                                     inDomains:NSUserDomainMask].firstObject;\n"
      "  const std::filesystem::path documents_root = host_docs.fileSystemRepresentation ?\n"
      "      std::filesystem::path(host_docs.fileSystemRepresentation) : xe_get_ios_documents_path();"),
     ("  NSArray<NSDictionary*>* external_records = ExternalLibraryLocationRecords();",
      "  NSArray<NSDictionary*>* external_records = @[];"),
     ("      const auto filename_lower = ToLowerAsciiCopy(filename);\n      if (entry.is_directory(ec)) {",
      "      const auto filename_lower = ToLowerAsciiCopy(filename);\n"
      "      if (entry.is_symlink(ec) || (!filename.empty() && filename.front() == '.')) {\n"
      "        it.disable_recursion_pending();\n"
      "      } else if (entry.is_directory(ec)) {"))
edit(xe/"kernel/xboxkrnl/xboxkrnl_usermode.cc",
     ("  auto function =\n      context->processor->backend()->code_cache()->LookupFunction(ex->pc());",
      "  auto cache = context->processor->backend()->code_cache();\n"
      "  auto function = cache ? cache->LookupFunction(ex->pc()) : nullptr;"))
edit(xe/"kernel/invocation_capture.cc",
     ("pc ? code_cache->LookupFunction(pc) : nullptr", "pc && code_cache ? code_cache->LookupFunction(pc) : nullptr"))
# The iOS 26 SDK predates the optional iOS 27 metrics and second-screen APIs.
edit(ios/"CMakeLists.txt",
     (("target_link_options(xenia-ui-ios PUBLIC", "target_link_libraries(xenia-ui-ios PUBLIC"), ""))
(ios/"shared/ios_state_reporting.mm").write_text(
    '#import "xenia/ui/ios/shared/ios_state_reporting.h"\nvoid xe_ios_state_reporting_note_title(uint32_t) {}\n')
edit(ios/"app/ios_external_display.mm",
     (("  if (@available(iOS 27.0, *)) {", "  return nil;\n}"), "  (void)view_controller;\n"))
edit(ios/"shared/ios_diagnostics.mm",
     (('  details[@"jit"] = xe::cpu::backend::IOSJitMemory::', '  xe_ios_session_note_crash_details(details);'),
      '  details[@"jit"] = @"none";\n'))
edit(ios/"settings/ios_config_catalog.mm",
     (("  IOSConfigSection jit;", "  return sections;"), ""),
     (("  IOSConfigSection automation;", "  IOSConfigSection dashboard;"), ""))
edit(ios/"launcher/ios_document_import_coordinator.mm",
     (("  if ([_host documentImportCoordinatorJITAcquired]) {", "\n}"),
      "  [_host documentImportCoordinatorLaunchGameAtPath:path displayName:displayName];"))
edit(ios/"launcher/ios_launcher_overlay_view.mm",
     ("  _jitWarningCard.hidden = _jitAcquired;", "  _jitWarningCard.hidden = YES;"),
     ("_memoryWarningCard.hidden = _memoryEntitlementEnabled || !_jitAcquired;", "_memoryWarningCard.hidden = _memoryEntitlementEnabled;"))
edit(ios/"app/ios_app_delegate.mm", ("[X360DeviceSetup registerPairing];", ""))
edit(ios/"settings/ios_settings_hub_view_controller.mm",
     (("                   [XeniaSettingsHubItem\n                       itemWithKind:XeniaSettingsHubCategoryKindDeveloperConnection",
       "                   [XeniaSettingsHubItem\n                       itemWithKind:XeniaSettingsHubCategoryKindAppearance"), ""),
     ("      return [X360DeviceSetup makeControllerWithCompletion:nil];", "      return nil;"))
view = ios/"app/ios_main_view_controller.mm"
edit(view,
     ("    X360UpdateShortcutParameters();", ""),
     (("- (void)presentJITRequiredAlertForLaunchPath:", "- (void)updateMemoryEntitlementStatusUI;"), ""),
     (("- (BOOL)requestStikDebugJITHandoffForPendingLaunchPath:", "- (void)setTouchLayoutEditModeActive:"), ""),
     ("- (void)scheduleNextJITPoll;\n",""),
     (("  // Start polling for JIT.", "  [self startJITPoll];"), ""),
     (("  if (!self.gameRunning) {\n    [self noteJITTurnedOff];", "  if (!self.gameRunning && self.launcherOverlayView.hidden"), ""),
     (("// JIT polling --", "- (void)setupLauncherOverlay {"), ""),
     # Keep the delegate entry point declared by XeniaViewController.
     ("- (void)setupLauncherOverlay {", "- (void)evaluateAutomaticJITIfNeeded {}\n\n- (void)setupLauncherOverlay {"),
     (("  self.launcherOverlayView.openStikDebugHandler = ^{", "  };"), "  self.launcherOverlayView.openStikDebugHandler = ^{\n"),
     (("- (void)updateJITStatusIndicator {", "- (void)updateMemoryEntitlementStatusUI {"), ""),
     (("- (void)presentJITRequiredAlertForLaunchPath:", "- (void)presentMemoryEntitlementWarningForLaunchPath:"), ""),
     (("- (BOOL)requestStikDebugJITHandoffForPendingLaunchPath:", "- (void)copyLaunchURLForGameAtIndex:"), ""),
     (("  if (!self.jitAcquired) {\n    pending_external_launch_path_", "  [self launchGameAtPath:launch_path displayName:display_name];"), ""),
     (("  if ([self noteJITTurnedOff]) {", "  if (!skipMemoryEntitlementWarning) {"), ""),
     (("  if ([self noteJITTurnedOff]) {", "  UIAlertController* alert ="), ""),
     ("  [self startJITPoll];", ""),
     ("  [self updateJITStatusIndicator];", ""),
     ("  [self updateJITAvailabilityUI];", ""),
     ("  [self evaluateAutomaticJITIfNeeded];", ""))
assert view.read_text().count("- (void)evaluateAutomaticJITIfNeeded {}") == 1
assert not re.search(r"X360DeviceSetup |X360JITIsUsable|IOSJitMemory::|requestAutomaticJIT", view.read_text())

# Build a separate copy of the host adapter, leaving the vendor checkout intact.
glue = source.parent/"XenithXbox360.mm"
shutil.copyfile(vendor/glue.name, glue)
shutil.copyfile(engine/"CPUReport.h", glue.parent/"CPUReport.h")
edit(glue,
     (('extern "C" BOOL X360JITIsUsable(void);', "\n"), ""),
     ("    [X360DeviceSetup registerPairing];", ""),
     (('+ (BOOL)needsJIT {', '+ (void)play:'), '+ (BOOL)needsJIT { return NO; }\n\n'),
     ('Status(X360JITIsUsable() ? @"Starting…" : @"Turning on JIT…");', 'Status(@"Starting…");'),
     ('  [g_host emulatorGameStarts:g_game];',
      '  ForgeBeginCPU(ForgeReportCPU);\n  [g_host emulatorGameStarts:g_game];'),
     ('#include <cstdio>', '#include <cstdio>\n#include "CPUReport.h"\n'
      '#include "xenia/cpu/xex_module.h"\n'
      'extern "C" bool ForgeRegisterImage(const void*,size_t);\n'
      'extern "C" void ForgeBeginCPU(void (*)(unsigned,unsigned,unsigned,const char*));\n'
      'static void ForgeReportCPU(unsigned,unsigned,unsigned,const char*);'),
     ('@implementation XenithXbox360\n', r'''
static void ForgeReportCPU(unsigned kind, unsigned pc, unsigned word, const char* reason) {
  @autoreleasepool {
    NSString* message = ForgeCPUMessage(pc,word,reason);
    dispatch_async(dispatch_get_main_queue(), ^{
      [g_host emulatorLog:message];
      if (kind==4 && g_game) {
        [g_host emulatorGame:g_game needsAttention:message];
        [XenithXbox360 quit];
      }
    });
  }
}

@implementation XenithXbox360
+ (BOOL)forgeInstall:(const void*)image length:(NSUInteger)length {
  return ForgeRegisterImage(image,length);
}
+ (NSData*)forgeModule:(NSData*)xex {
  auto bytes=std::span<const uint8_t>(static_cast<const uint8_t*>(xex.bytes),xex.length);
  auto image=xe::cpu::ReadXexHostImage(bytes);
  if (!image || image->data.empty()) return nil;
  return [NSData dataWithBytes:image->data.data() length:image->data.size()];
}
'''))
print("PowerPC interpreter installed in staged sources")
