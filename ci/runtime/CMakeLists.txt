# Builds only the ReXGlue libraries for iPhone. No game files are needed.
cmake_minimum_required(VERSION 3.25)
project(FC3Runtime LANGUAGES C CXX OBJC OBJCXX)
set(CMAKE_CXX_STANDARD 23)
set(REXGLUE_ENABLE_TRACY OFF CACHE BOOL "")
set(REXGLUE_BUILD_TESTS OFF CACHE BOOL "")
add_subdirectory("${FC3_SDK}" sdk EXCLUDE_FROM_ALL)
add_custom_target(fc3runtime)
add_dependencies(fc3runtime rexapp rexxam rexxbdm rexxenos rexkernel rexppc rexbase
  rexfilesystem rexapu rexhid rexui rexgpu-xenos-vulkan rexui-sdl3 rexapu-sdl3 rexhid-sdl3)
