cmake_minimum_required(VERSION 3.16)
project(kwin-mac-gestures-plugin)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

find_package(ECM 6.0 REQUIRED NO_MODULE)
set(CMAKE_MODULE_PATH ${CMAKE_MODULE_PATH} ${ECM_MODULE_PATH})

include(KDEInstallDirs)
include(KDECMakeSettings)
include(KDECompilerSettings NO_POLICY_SCOPE)

find_package(Qt6 REQUIRED COMPONENTS Core DBus Gui Qml Quick Widgets)
find_package(KF6 6.0 REQUIRED COMPONENTS Config CoreAddons Service WindowSystem)
find_package(KWin REQUIRED)

add_library(kwin4_effect_macgestures SHARED
    macgestures.cpp
    plugin.cpp
)
# KWin 6.3 takes the effect's id from the file name: no "lib" prefix, so it
# matches metadata.json's Id.
set_target_properties(kwin4_effect_macgestures PROPERTIES PREFIX "")
# For testing a rebuild without logging out: KWin keeps an unloaded plugin's
# library mapped, so a new build must be loaded under a new file name (= id).
if(MACGESTURES_DEV_NAME)
    set_target_properties(kwin4_effect_macgestures PROPERTIES OUTPUT_NAME ${MACGESTURES_DEV_NAME})
    # Only dev builds load QML from DevQmlDir: the installed plugin always
    # uses its own built-in copy, even if a dev setting was left behind.
    target_compile_definitions(kwin4_effect_macgestures PRIVATE MACGESTURES_DEV_BUILD)
endif()

# The QML is compiled in: plugin/host.qml, and the switcher shared with the
# KWin script (contents/ui/Switcher.qml), so there is one copy of it.
set_source_files_properties(${CMAKE_CURRENT_SOURCE_DIR}/../contents/ui/Switcher.qml
    PROPERTIES QT_RESOURCE_ALIAS Switcher.qml)
set_source_files_properties(${CMAKE_CURRENT_SOURCE_DIR}/../contents/ui/Slider.qml
    PROPERTIES QT_RESOURCE_ALIAS Slider.qml)
qt_add_resources(kwin4_effect_macgestures "macgestures_qml"
    PREFIX "/macgestures"
    FILES
        host.qml
        ${CMAKE_CURRENT_SOURCE_DIR}/../contents/ui/Switcher.qml
        ${CMAKE_CURRENT_SOURCE_DIR}/../contents/ui/Slider.qml
)

target_link_libraries(kwin4_effect_macgestures
    Qt6::Core
    Qt6::DBus
    Qt6::Gui
    Qt6::Qml
    Qt6::Quick
    KF6::ConfigCore
    KF6::CoreAddons
    KF6::Service
    KWin::kwin
)

install(TARGETS kwin4_effect_macgestures
    DESTINATION ${KDE_INSTALL_QTPLUGINDIR}/kwin/effects/plugins/)
