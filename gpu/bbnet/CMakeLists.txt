# bbport online module: libbbnet.so, the PS4 network and PSN libraries with the shadNet client
# (shadp2p, a shadPS4 fork, GPL-2.0), loaded by the runtime only for online play
# (src/runtime_net.c). Its headers (include/) extend the port's shim for these libraries alone;
# everything in it is hidden and bound to itself (-Bsymbolic) except bbnet.h's two calls, so its
# copies of shadPS4's kernel shims and symbol table never meet libbbgpu's.
# Needs protobuf, nlohmann_json, OpenSSL, zlib and miniupnpc (shell.nix); without them the port
# builds without it and plays offline (gpu/CMakeLists.txt: BB_NET).

set(SHADNET_PROTO_OUT "${CMAKE_CURRENT_BINARY_DIR}/shadnet_proto_gen")
file(MAKE_DIRECTORY "${SHADNET_PROTO_OUT}")
add_custom_command(
    OUTPUT "${SHADNET_PROTO_OUT}/shadnet.pb.cc" "${SHADNET_PROTO_OUT}/shadnet.pb.h"
    COMMAND protobuf::protoc "--proto_path=${CMAKE_CURRENT_SOURCE_DIR}/shadps4/shadnet"
            "--cpp_out=${SHADNET_PROTO_OUT}" "${CMAKE_CURRENT_SOURCE_DIR}/shadps4/shadnet/shadnet.proto"
    DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/shadps4/shadnet/shadnet.proto")
file(GLOB_RECURSE BBNET_SOURCES CONFIGURE_DEPENDS shadps4/core/libraries/network/*.cpp
    shadps4/core/libraries/np/*.cpp shadps4/shadnet/*.cpp)
# Trophies and the system dialogs stay in the C runtime; their shadPS4 versions need the
# emulator's UI layers.
list(FILTER BBNET_SOURCES EXCLUDE REGEX
    "np_trophy|trophy_ui|np_sns_facebook_dialog|np_profile_dialog/|np_commerce/")

add_library(bbnet SHARED ${BBNET_SOURCES} "${SHADNET_PROTO_OUT}/shadnet.pb.cc" bbnet_glue.cpp)
# The module's own headers first, then the port's shim and shadPS4 (common/, logging).
target_include_directories(bbnet PRIVATE include shadps4 shadps4/shadnet "${SHADNET_PROTO_OUT}"
    ${CMAKE_CURRENT_SOURCE_DIR} ../shim ../shadps4 ../third_party/imgui ../third_party/httplib)
target_compile_definitions(bbnet PRIVATE BOOST_ASIO_STANDALONE NDEBUG
    CPPHTTPLIB_OPENSSL_SUPPORT CPPHTTPLIB_ZLIB_SUPPORT)
if (WIN32)
    target_compile_definitions(bbnet PRIVATE NOMINMAX WIN32_LEAN_AND_MEAN _CRT_SECURE_NO_WARNINGS)
endif()
target_compile_options(bbnet PRIVATE -fvisibility=hidden -fvisibility-inlines-hidden
    -Wno-deprecated-declarations -Wno-missing-field-initializers)
if (WIN32)
    # shadPS4's network epoll layer uses wepoll on Windows.
    include(FetchContent)
    FetchContent_Declare(wepoll
        GIT_REPOSITORY https://github.com/piscisaureus/wepoll.git
        GIT_TAG v1.5.8
        GIT_SHALLOW TRUE)
    FetchContent_GetProperties(wepoll)
    if (NOT wepoll_POPULATED)
        FetchContent_Populate(wepoll)
    endif()
    add_library(wepoll STATIC "${wepoll_SOURCE_DIR}/wepoll.c")
    target_include_directories(wepoll PUBLIC "${wepoll_SOURCE_DIR}")
    target_link_libraries(wepoll PRIVATE ws2_32)
    target_link_libraries(bbnet PRIVATE wepoll ws2_32 iphlpapi crypt32 bcrypt)
else()
    target_link_options(bbnet PRIVATE -Wl,-Bsymbolic -Wl,--exclude-libs,ALL)
endif()
# libbbgpu (already in the process) provides shadPS4's common code: logging, threads' names.
set_target_properties(bbnet PROPERTIES BUILD_RPATH "\$ORIGIN" INSTALL_RPATH "\$ORIGIN"
    LIBRARY_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}"
    RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}") # beside libbbgpu.so, where the runtime looks
if (WIN32)
    # On Windows libbbgpu is a static library linked into bb-probe.exe, so compile the small
    # subset of shadPS4 common sources directly into libbbnet.dll instead of linking bbgpu.
    target_sources(bbnet PRIVATE
        ../shadps4/common/error.cpp
        ../shadps4/common/io_file.cpp
        ../shadps4/common/path_util.cpp
        ../shadps4/common/string_util.cpp
        ../shadps4/common/thread.cpp
        ../shim/common/logging/log.cpp)
    target_link_libraries(bbnet PRIVATE nlohmann_json::nlohmann_json protobuf::libprotobuf
        OpenSSL::SSL OpenSSL::Crypto ZLIB::ZLIB "${MINIUPNPC_LIBRARY}" Vulkan::Headers fmt::fmt
        Boost::headers magic_enum::magic_enum mincore ntdll)
else()
    target_link_libraries(bbnet PRIVATE bbgpu nlohmann_json::nlohmann_json protobuf::libprotobuf
        OpenSSL::SSL OpenSSL::Crypto ZLIB::ZLIB "${MINIUPNPC_LIBRARY}" Vulkan::Headers fmt::fmt
        Boost::headers magic_enum::magic_enum)
endif()
target_include_directories(bbnet PRIVATE "${MINIUPNPC_INCLUDE}")

# gvnet-server (server/gvnet_server.cpp): a small shadNet server for playing instances of the game
# with each other on one computer or a LAN (matchmaking rooms and the players' addresses).
add_executable(gvnet-server server/gvnet_server.cpp "${SHADNET_PROTO_OUT}/shadnet.pb.cc")
target_include_directories(gvnet-server PRIVATE "${SHADNET_PROTO_OUT}")
target_link_libraries(gvnet-server PRIVATE protobuf::libprotobuf)
if (WIN32)
    target_link_libraries(gvnet-server PRIVATE ws2_32)
endif()
set_target_properties(gvnet-server PROPERTIES RUNTIME_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}")
