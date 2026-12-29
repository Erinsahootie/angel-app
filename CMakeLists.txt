cmake_minimum_required(VERSION 3.21)
project(angel-app VERSION 0.2.0 LANGUAGES CXX)
# SPDX-License-Identifier: GPL-3.0-or-later
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_AUTOMOC ON)
include(GNUInstallDirs)
find_package(Qt6 REQUIRED COMPONENTS Core Gui Qml Quick QuickControls2 Widgets Network)
find_program(CARGO cargo REQUIRED)
set(RUST_TARGET_DIR ${CMAKE_BINARY_DIR}/cargo)
set(RUST_LIB ${RUST_TARGET_DIR}/release/libangel_core.a)
add_custom_command(OUTPUT ${RUST_LIB}
  COMMAND ${CMAKE_COMMAND} -E env CARGO_TARGET_DIR=${RUST_TARGET_DIR}
          ${CARGO} build --release --offline --manifest-path ${CMAKE_SOURCE_DIR}/Cargo.toml
  DEPENDS ${CMAKE_SOURCE_DIR}/src/lib.rs ${CMAKE_SOURCE_DIR}/Cargo.toml
  COMMENT "Building Rust Angel core" VERBATIM)
add_custom_target(rust_core DEPENDS ${RUST_LIB})
add_library(angel_core STATIC IMPORTED GLOBAL)
set_target_properties(angel_core PROPERTIES IMPORTED_LOCATION ${RUST_LIB})
add_dependencies(angel_core rust_core)
qt_add_executable(angel cpp/main.cpp)
set_source_files_properties(qml/Main.qml PROPERTIES QT_RESOURCE_ALIAS Main.qml)
qt_add_resources(angel "angel_qml" PREFIX "/angel" FILES qml/Main.qml)
target_link_libraries(angel PRIVATE Qt6::Core Qt6::Gui Qt6::Qml Qt6::Quick
  Qt6::QuickControls2 Qt6::Widgets Qt6::Network angel_core ${CMAKE_DL_LIBS} pthread m)
install(TARGETS angel RUNTIME DESTINATION lib/angel-app)
install(FILES packaging/angel.desktop DESTINATION ${CMAKE_INSTALL_DATADIR}/applications)
install(FILES assets/icons/angel.svg DESTINATION ${CMAKE_INSTALL_DATADIR}/icons/hicolor/scalable/apps)
foreach(icon_size 16 24 32 48 64 128 256 512)
  install(FILES assets/icons/png/angel-${icon_size}.png
          DESTINATION ${CMAKE_INSTALL_DATADIR}/icons/hicolor/${icon_size}x${icon_size}/apps
          RENAME angel.png)
endforeach()
install(PROGRAMS tools/angelctl DESTINATION ${CMAKE_INSTALL_BINDIR})
install(FILES README.md LICENSE DESTINATION ${CMAKE_INSTALL_DATADIR}/doc/angel-app)
