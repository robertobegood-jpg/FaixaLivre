include(FetchContent)

FetchContent_Declare(faixalivre_utfcpp
  URL https://codeload.github.com/nemtrif/utfcpp/tar.gz/refs/tags/v4.0.9
  URL_HASH SHA256=397a9a2a6ed5238f854f490b0177b840abc6b62571ec3e07baa0bb94d3f14d5a
)
FetchContent_Declare(faixalivre_taglib
  URL https://codeload.github.com/taglib/taglib/tar.gz/refs/tags/v2.3.2
  URL_HASH SHA256=cda2d6dac7f12a84e46fbb0907bb1a1ec0679e4722b5237576be5563e295244e
)

function(faixalivre_add_taglib)
  FetchContent_GetProperties(faixalivre_utfcpp)
  if(NOT faixalivre_utfcpp_POPULATED)
    FetchContent_Populate(faixalivre_utfcpp)
  endif()
  set(utf8cpp_INCLUDE_DIR "${faixalivre_utfcpp_SOURCE_DIR}/source")
  set(BUILD_SHARED_LIBS ON)
  set(BUILD_TESTING OFF)
  set(WITH_ZLIB OFF)
  FetchContent_GetProperties(faixalivre_taglib)
  if(NOT faixalivre_taglib_POPULATED)
    FetchContent_Populate(faixalivre_taglib)
  endif()
  add_subdirectory("${faixalivre_taglib_SOURCE_DIR}"
    "${faixalivre_taglib_BINARY_DIR}" EXCLUDE_FROM_ALL)
  if(MSVC)
    target_compile_options(tag PRIVATE /EHsc /MP4)
    target_compile_options(tag_c PRIVATE /EHsc)
  endif()
  set(FAIXALIVRE_TAGLIB_SOURCE_DIR "${faixalivre_taglib_SOURCE_DIR}" PARENT_SCOPE)
  set(FAIXALIVRE_UTFCPP_SOURCE_DIR "${faixalivre_utfcpp_SOURCE_DIR}" PARENT_SCOPE)
endfunction()

faixalivre_add_taglib()
