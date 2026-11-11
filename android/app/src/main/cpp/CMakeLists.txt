cmake_minimum_required(VERSION 3.22)
project(carcare_qwen LANGUAGES CXX)

# Built separately with the pinned NDK; the app consumes the resulting jniLibs.
if(NOT ANDROID OR NOT ANDROID_ABI STREQUAL "arm64-v8a")
    message(FATAL_ERROR "CarCare Qwen requires an Android arm64-v8a toolchain")
endif()

set(CARCARE_RUNTIME_DIR "${CMAKE_CURRENT_LIST_DIR}/../jniLibs/arm64-v8a"
    CACHE PATH "Pinned llama.cpp Android shared libraries")
set(CARCARE_INCLUDE_DIR "${CMAKE_CURRENT_LIST_DIR}/include"
    CACHE PATH "Headers from the same pinned llama.cpp build")
if(NOT EXISTS "${CARCARE_INCLUDE_DIR}/llama.h")
    message(FATAL_ERROR "Missing pinned llama.h in CARCARE_INCLUDE_DIR")
endif()

foreach(name IN ITEMS llama ggml ggml-base ggml-cpu)
    if(NOT EXISTS "${CARCARE_RUNTIME_DIR}/lib${name}.so")
        message(FATAL_ERROR "Missing pinned runtime library lib${name}.so")
    endif()
    add_library(carcare_prebuilt_${name} SHARED IMPORTED)
    set_target_properties(carcare_prebuilt_${name} PROPERTIES
        IMPORTED_LOCATION "${CARCARE_RUNTIME_DIR}/lib${name}.so")
endforeach()

add_library(carcare_qwen SHARED carcare_qwen.cpp)
target_compile_features(carcare_qwen PRIVATE cxx_std_17)
target_include_directories(carcare_qwen PRIVATE "${CARCARE_INCLUDE_DIR}")
target_compile_options(carcare_qwen PRIVATE -Wall -Wextra)
target_link_options(carcare_qwen PRIVATE
    "-Wl,--no-undefined" "-Wl,-z,max-page-size=16384" "-Wl,-z,common-page-size=16384")
set_target_properties(carcare_qwen PROPERTIES
    CXX_VISIBILITY_PRESET hidden VISIBILITY_INLINES_HIDDEN YES)
target_link_libraries(carcare_qwen PRIVATE
    carcare_prebuilt_llama carcare_prebuilt_ggml carcare_prebuilt_ggml-base
    carcare_prebuilt_ggml-cpu log android)
