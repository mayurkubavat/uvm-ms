cmake_minimum_required(VERSION 3.16)
project(uvm_ms LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

# Default Accellera installation prefix (override via -DACCELLERA_ROOT=... or CMAKE_PREFIX_PATH).
set(ACCELLERA_ROOT "$ENV{HOME}/.local/opt/accellera" CACHE PATH
    "Root directory containing Accellera systemc, uvm-systemc, crave, fc4sc, and systemc-ams")

foreach(_pkg IN ITEMS systemc uvm-systemc crave fc4sc systemc-ams)
  if(EXISTS "${ACCELLERA_ROOT}/${_pkg}")
    list(APPEND CMAKE_PREFIX_PATH "${ACCELLERA_ROOT}/${_pkg}")
  endif()
endforeach()

# On macOS with Homebrew, ensure Boost (used by CRAVE headers) is discoverable.
if(EXISTS "/opt/homebrew")
  list(APPEND CMAKE_PREFIX_PATH "/opt/homebrew")
endif()

find_package(SystemCLanguage CONFIG REQUIRED)
find_package(UVMSystemC CONFIG REQUIRED)
find_package(crave CONFIG REQUIRED)
find_package(FC4SC CONFIG REQUIRED)
find_package(SystemCAMS CONFIG QUIET)

enable_testing()

add_executable(uvm_ms_uvmsc_crave_fc4sc_test
  tests/cpp/test_uvmsc_crave_fc4sc_ms.cpp
)

target_link_libraries(uvm_ms_uvmsc_crave_fc4sc_test
  PRIVATE
    UVMSystemC::uvm-systemc
    crave::crave
    FC4SC::fc4sc
    SystemC::systemc
)

# Set RPATH so runtime finds Accellera shared libraries (libsystemc, libuvm-systemc, libcrave, libz3).
set_target_properties(uvm_ms_uvmsc_crave_fc4sc_test PROPERTIES
  BUILD_RPATH "${ACCELLERA_ROOT}/systemc/lib;${ACCELLERA_ROOT}/uvm-systemc/lib;${ACCELLERA_ROOT}/crave/lib"
)

add_test(NAME uvm_ms_uvmsc_crave_fc4sc_test
  COMMAND uvm_ms_uvmsc_crave_fc4sc_test
)
