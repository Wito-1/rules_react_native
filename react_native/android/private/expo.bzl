"""Expo modules: the generated `expo.modules.ExpoModulesPackageList`, and Expo Modules v2's native library."""

load(":aar.bzl", "AndroidLibraryInfo", "appmodules_unit", "merge_android_infos")
load(":library.bzl", "react_native_android_library")

def _kotlin_string(s):
    return '"%s"' % s.replace("\\", "\\\\").replace('"', '\\"').replace("$", "\\$")

def _expo_package_list_source_impl(ctx):
    packages = ",\n".join(["      %s()" % p for p in ctx.attr.packages])
    modules = ",\n".join([
        "      %s::class.java to %s" % (cls, _kotlin_string(name) if name else "null")
        for cls, name in sorted(ctx.attr.modules.items())
    ])
    services = ",\n".join(["      %s::class.java" % s for s in ctx.attr.services])

    # Same class as expo-modules-autolinking's GeneratePackagesListTask writes; ExpoModulesPackage
    # finds it by name through reflection.
    content = """package expo.modules

import expo.modules.core.interfaces.Package
import expo.modules.kotlin.ModulesProvider
import expo.modules.kotlin.modules.Module

class ExpoModulesPackageList : ModulesProvider {
  companion object {
    val packagesList: List<Package> = listOf<Package>(
%s
    )

    val modulesMap: Map<Class<out Module>, String?> = mapOf<Class<out Module>, String?>(
%s
    )

    @JvmStatic
    fun getPackageList(): List<Package> {
      return packagesList
    }
  }

  override fun getModulesMap(): Map<Class<out Module>, String?> {
    return modulesMap
  }

  override fun getServices(): List<Class<out expo.modules.kotlin.services.Service>> {
    return listOf<Class<out expo.modules.kotlin.services.Service>>(
%s
    )
  }
}
""" % (packages, modules, services)
    out = ctx.actions.declare_file(ctx.label.name + "/ExpoModulesPackageList.kt")
    ctx.actions.write(out, content)
    return [DefaultInfo(files = depset([out]))]

_expo_package_list_source = rule(
    implementation = _expo_package_list_source_impl,
    attrs = {
        "modules": attr.string_dict(),
        "packages": attr.string_list(),
        "services": attr.string_list(),
    },
)

def react_native_expo_package_list(name, packages = [], modules = {}, services = [], deps = [], **kwargs):
    """`expo.modules.ExpoModulesPackageList`: the Expo modules, packages and services an app links.

    What Expo's Gradle plugin generates from `expo-modules-autolinking resolve`; `react_native_autolink`
    writes this target for apps that depend on `expo`. The `expo` package's ExpoModulesPackage loads
    it by name.

    Args:
        name: Target name.
        packages: `expo.modules.core.interfaces.Package` classes, instantiated in this order.
        modules: Expo module classes, `{class: name}`; an empty name keeps the module's own.
        services: `expo.modules.kotlin.services.Service` classes.
        deps: The Expo module libraries that define those classes.
        **kwargs: Common attributes (visibility, tags).
    """
    _expo_package_list_source(
        name = name + "_src",
        packages = packages,
        modules = modules,
        services = services,
        visibility = ["//visibility:private"],
        tags = kwargs.get("tags"),
    )
    # An Android library rather than a plain Java one: it compiles against react-android (and its
    # Kotlin stdlib), like the modules it lists.
    react_native_android_library(
        name = name,
        srcs = [":%s_src" % name],
        package = "expo.modules.packagelist",
        deps = deps,
        **kwargs
    )

def _expo_modules_v2_impl(ctx):
    files = ctx.files.cpp
    roots = [f.dirname for f in files if f.basename == "CMakeLists.txt"]
    if not roots:
        fail("%s has no CMakeLists.txt" % ctx.attr.cpp.label)
    root = sorted(roots, key = len)[0]

    def under(d):
        return [f for f in files if f.path.startswith("%s/%s/" % (root, d))]

    # As its CMakeLists.txt: expo-modules-v2 without its own OnLoad.cpp (the React binding's
    # registers both), the React binding, and expo-jsi, a static library there.
    srcs = [
        f
        for f in under("expo-modules-v2") + under("expo-modules-v2-react") + under("expo-jsi/expo-jsi")
        if f.extension == "cpp" and f.path != "%s/expo-modules-v2/OnLoad.cpp" % root
    ]
    kolibri = ctx.attr.kolibri[AndroidLibraryInfo]
    unit = appmodules_unit(
        key = "%s#expo-modules-v2" % ctx.label,
        soname = "expo-modules-v2",
        srcs = srcs,
        trees = [f for f in files if f.extension == "h"] + kolibri.cc_headers.to_list(),
        includes = [root, root + "/expo-jsi"] + kolibri.cc_include_dirs.to_list(),
        links = ["kolibri"],
        copts = [
            "-fvisibility=hidden",
            "-fvisibility-inlines-hidden",
            # kolibri's archive is built with default visibility; its symbols stay local too.
            "-Wl,--exclude-libs,ALL",
        ],
    )
    return [merge_android_infos(appmodules = [unit], static_libs = kolibri.static_libs.to_list())]

react_native_expo_modules_v2 = rule(
    implementation = _expo_modules_v2_impl,
    doc = """libexpo-modules-v2.so, the native runtime of Expo Modules v2 (modules whose Kotlin extends
`io.github.expo.modules.v2.Module`), which expo-modules-core's Gradle build compiles from
`io.github.expo:expo-modules-v2-react`'s C++ sources (its `cpp@zip`) and kolibri's static library.
Generated by autolinking as a dependency of expo-modules-core.""",
    attrs = {
        "cpp": attr.label(mandatory = True, allow_files = True, doc = "The unpacked `expo-modules-v2-react:<version>:cpp@zip`."),
        "kolibri": attr.label(mandatory = True, providers = [AndroidLibraryInfo], doc = "`io.github.expo.kolibri:kolibri-android`: headers and libkolibri.a."),
    },
)
