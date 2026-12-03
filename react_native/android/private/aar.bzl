"""AndroidLibraryInfo and the import rule for one unpacked Maven artifact (AAR or JAR)."""

load("@rules_java//java/common:java_common.bzl", "java_common")
load("@rules_java//java/common:java_info.bzl", "JavaInfo")

AndroidLibraryInfo = provider(
    doc = "Android-specific parts of a library and everything it depends on.",
    fields = {
        "resources": "depset[struct(package, flata, r_txt, manifest)], dependencies before dependents so later entries win when linked as overlays",
        "native_libs": "depset[struct(abi, file)]",
        "native_debug_libs": "depset[struct(abi, file)]: unstripped copies of native_libs built here, for crash symbolication",
        "static_libs": "depset[struct(abi, file)]: static libraries (an AAR's prefab/ `.a` files) a shared library may link, never packaged",
        "native_symbols": "depset[struct(abi, file)]: symbol tables of prebuilt native_libs (an AAR's prefab/ copies, debug info stripped); the app bundle takes those whose build ID matches a packaged library",
        "assets": "depset[struct(path, file)]",
        "cc_headers": "depset[File]: prefab headers, for compiling against the library's native code",
        "cc_include_dirs": "depset[str]: include roots of `cc_headers`",
        "compile_jars": "depset[File]: the library's jars plus its API closure, i.e. what a dependent compiles against (Gradle's compileClasspath)",
        "runtime_jars": "depset[File]: every jar the library needs at run time, to be dexed into the app",
        "react_packages": "depset[str]: ReactPackage classes the app's PackageList must instantiate",
        "maven_runtime": "depset[str]: names of Maven artifacts (`group_artifact`) libraries compile against only; the app takes them from its own Maven set",
        "proguard_specs": "depset[struct(file, path)]: consumer R8/ProGuard rules (AAR proguard.txt, `consumerProguardFiles`); `path` may point inside `file` when it's a directory",
        "appmodules": "depset[struct]: C++ to compile into libappmodules.so and register in autolinking.cpp; see `appmodules_unit`",
    },
)

def appmodules_unit(
        key,
        codegen = None,
        codegen_cc_dirs = None,
        register_codegen_components = True,
        srcs = [],
        hdrs = [],
        trees = [],
        tree_src_dirs = [],
        includes = [],
        component_descriptors = [],
        cxx_modules = {},
        soname = None,
        defines = [],
        links = [],
        exported_trees = [],
        exported_includes = [],
        imported = {},
        copts = []):
    """What one library contributes to libappmodules.so, or a shared library of its own.

    Args:
        key: Deduplicates units reached through several paths (diamonds).
        codegen: ReactNativeCodegenInfo, or None. Its C++ is compiled in and its
            `<library>_ModuleProvider` registered.
        codegen_cc_dirs: Directories of the codegen output (relative to its jni/ root, "." for
            the root itself; not recursive) whose sources are compiled. None compiles all of it.
            Libraries that ship their own copy of the generated `<lib>.cpp` compile only the
            components directory, as their CMakeLists.txt does.
        register_codegen_components: Register the codegen'd component descriptors with
            `<library>_registerComponentDescriptorsFromCodegen`. Libraries whose components have
            hand-written descriptors (codegen `interfaceOnly`) list them in `component_descriptors`
            instead, as react-native.config.js does.
        srcs: C/C++ source Files.
        hdrs: Header Files.
        trees: Tree artifacts (e.g. an npm package) that `tree_src_dirs` and `includes` point into.
        tree_src_dirs: Exec paths inside `trees` of directories whose sources are compiled, or of
            single source files.
        includes: Exec paths of include roots; searched before codegen output.
        component_descriptors: C++ ComponentDescriptor classes to register.
        cxx_modules: Pure C++ TurboModules, `{class: header}`: `class::kModuleName` maps to
            `std::make_shared<class>(jsInvoker)`.
        soname: Build `lib<soname>.so` from this unit instead of compiling it into
            libappmodules.so: a library's own native library (Gradle's `externalNativeBuild`),
            which its Java loads by name.
        defines: Preprocessor definitions for a `soname` unit.
        links: For a `soname` unit, other native libraries it links (without `lib`/`.so`): another
            unit's soname, whose includes and exported includes it also gets, or a library from
            an AAR (prefab).
        exported_trees: For a `soname` unit, tree artifacts holding `exported_includes`.
        exported_includes: For a `soname` unit, exec paths of include roots that units linking it
            compile against (its prefab headers), on top of its `includes`.
        imported: For a `soname` unit, `{abi: File}`: a prebuilt lib<soname>.so (CMake's
            `IMPORTED` library) that is packaged and linked as it is instead of being built. Its
            `includes` are what units linking it compile against.
        copts: For a `soname` unit, more compiler flags.

    Returns:
        struct, safe to put in a depset.
    """
    return struct(
        key = key,
        codegen_library = codegen.library_name if codegen else None,
        jni = codegen.jni if codegen else None,
        codegen_cc_dirs = tuple(codegen_cc_dirs) if codegen_cc_dirs != None else None,
        register_codegen_components = register_codegen_components,
        srcs = tuple(srcs),
        hdrs = tuple(hdrs),
        trees = tuple(trees),
        tree_src_dirs = tuple(tree_src_dirs),
        includes = tuple(includes),
        component_descriptors = tuple(component_descriptors),
        cxx_modules = tuple([struct(cls = c, header = h) for c, h in sorted(cxx_modules.items())]),
        soname = soname,
        defines = tuple(defines),
        links = tuple(links),
        exported_trees = tuple(exported_trees),
        exported_includes = tuple(exported_includes),
        imported = tuple(sorted(imported.items())),
        copts = tuple(copts),
    )

AndroidMavenSetInfo = provider(
    doc = "Every artifact of one Maven lockfile, by target name.",
    fields = {"artifacts": "dict[str, Target]"},
)

def resolve_app_deps(deps):
    """An app's deps plus the Maven artifacts its libraries need, taken from the app's own set.

    Libraries compile against their Maven dependencies only (from the consumer's release set); the
    app ships them from the set among its deps, so a debug app gets them from the debug set.

    Args:
        deps: The app's deps, including one target with AndroidMavenSetInfo.

    Returns:
        list of targets, the needed artifacts first.
    """
    needed = depset(transitive = [i.maven_runtime for i in collect_android_infos(deps)]).to_list()
    if not needed:
        return deps
    sets = [d for d in deps if AndroidMavenSetInfo in d]
    if not sets:
        fail("libraries need Maven artifacts %s, but the app has no Maven set among its deps" % needed)
    artifacts = sets[0][AndroidMavenSetInfo].artifacts
    missing = [n for n in needed if n not in artifacts]
    if missing:
        fail(("libraries need Maven artifacts %s, which %s doesn't pin. Add them to the spec's " +
              "\"libraries\" and re-pin.") % (missing, sets[0].label))
    return [artifacts[n] for n in needed] + deps

def _android_maven_set_impl(ctx):
    return [
        merge_android_infos(deps = ctx.attr.roots, exports = ctx.attr.roots),
        java_common.merge([d[JavaInfo] for d in ctx.attr.roots if JavaInfo in d]),
        AndroidMavenSetInfo(artifacts = {name: target for target, name in ctx.attr.artifacts.items()}),
    ]

android_maven_set = rule(
    implementation = _android_maven_set_impl,
    doc = "`@<repo>//:all`: the lockfile's roots (what an app compiles against and ships), plus every artifact by name.",
    attrs = {
        "artifacts": attr.label_keyed_string_dict(providers = [AndroidLibraryInfo]),
        "roots": attr.label_list(providers = [AndroidLibraryInfo]),
    },
)

def collect_android_infos(deps):
    return [d[AndroidLibraryInfo] for d in deps if AndroidLibraryInfo in d]

def merge_android_infos(
        deps = [],
        exports = [],
        resources = [],
        native_libs = [],
        native_debug_libs = [],
        native_symbols = [],
        static_libs = [],
        assets = [],
        cc_headers = [],
        cc_include_dirs = [],
        jars = [],
        react_packages = [],
        proguard_specs = [],
        maven_runtime = [],
        appmodules = []):
    """Builds an AndroidLibraryInfo from a target's own parts and its deps/exports.

    Args:
        deps: Targets this one needs at run time (AndroidLibraryInfo or plain JavaInfo).
        exports: The subset of `deps` that is part of this target's API.
        resources: This target's own resource structs.
        native_libs: This target's own native library structs.
        native_debug_libs: Unstripped copies of `native_libs`.
        native_symbols: Symbol tables of prebuilt `native_libs`.
        static_libs: Static libraries a shared library may link (`links`).
        assets: This target's own asset structs.
        cc_headers: This target's own prefab headers.
        cc_include_dirs: Include roots of `cc_headers`.
        jars: This target's own jars.
        react_packages: This target's own ReactPackage class names.
        appmodules: This target's own `appmodules_unit`s.
        proguard_specs: This target's own consumer rules, as `struct(file, path)`.
        maven_runtime: Maven artifact names this target needs the app to ship.

    Returns:
        AndroidLibraryInfo.
    """
    infos = collect_android_infos(deps)
    export_infos = collect_android_infos(exports)

    # Plain java_library deps carry only JavaInfo; their full compile classpath is API to us.
    java_only = [d[JavaInfo] for d in deps if AndroidLibraryInfo not in d and JavaInfo in d]
    java_only_exports = [d[JavaInfo] for d in exports if AndroidLibraryInfo not in d and JavaInfo in d]
    return AndroidLibraryInfo(
        resources = depset(resources, transitive = [i.resources for i in infos], order = "postorder"),
        native_libs = depset(native_libs, transitive = [i.native_libs for i in infos]),
        native_debug_libs = depset(native_debug_libs, transitive = [i.native_debug_libs for i in infos]),
        native_symbols = depset(native_symbols, transitive = [i.native_symbols for i in infos]),
        static_libs = depset(static_libs, transitive = [i.static_libs for i in infos]),
        assets = depset(assets, transitive = [i.assets for i in infos]),
        cc_headers = depset(cc_headers, transitive = [i.cc_headers for i in infos]),
        cc_include_dirs = depset(cc_include_dirs, transitive = [i.cc_include_dirs for i in infos]),
        compile_jars = depset(
            jars,
            transitive = [i.compile_jars for i in export_infos] + [j.transitive_compile_time_jars for j in java_only_exports],
        ),
        runtime_jars = depset(
            jars,
            transitive = [i.runtime_jars for i in infos] + [j.transitive_runtime_jars for j in java_only],
        ),
        react_packages = depset(react_packages, transitive = [i.react_packages for i in infos]),
        appmodules = depset(appmodules, transitive = [i.appmodules for i in infos]),
        proguard_specs = depset(proguard_specs, transitive = [i.proguard_specs for i in infos]),
        maven_runtime = depset(maven_runtime, transitive = [i.maven_runtime for i in infos]),
    )

# Artifacts whose native libraries React Native's own code is linked against. Other AARs sometimes
# ship their own build of the same files (react-native-mmkv's MMKV ships libc++_shared.so); React
# Native's Gradle plugin `pickFirst`s those, which leaves the winner to dependency order.
_REACT_NATIVE_NATIVE_ARTIFACTS = [
    "com.facebook.fbjni:fbjni",
    "com.facebook.hermes:hermes-android",
    "com.facebook.react:react-android",
]

def pick_native_libs(native_libs):
    """Drops other artifacts' copies of a native library that React Native's own artifacts ship.

    Args:
        native_libs: list of struct(abi, file[, react_native]).

    Returns:
        The list, in the same order, without the shadowed copies. Differing copies of any other
        library are all kept, for packaging to reject.
    """
    from_react_native = {(l.abi, l.file.basename): True for l in native_libs if getattr(l, "react_native", False)}
    return [
        l
        for l in native_libs
        if getattr(l, "react_native", False) or (l.abi, l.file.basename) not in from_react_native
    ]

def _dirname(path):
    return path[:path.rfind("/")]

def compile_resources(ctx, aapt2, name, res_dir, res_files):
    """Compiles one res/ directory into a .flata archive.

    Args:
        ctx: Rule context.
        aapt2: The aapt2 executable.
        name: Output basename.
        res_dir: Path of the res/ directory.
        res_files: Its files (action inputs).

    Returns:
        The .flata File.
    """
    flata = ctx.actions.declare_file(name + ".flata")
    args = ctx.actions.args()
    args.add_all(["compile", "--legacy", "--dir", res_dir, "-o", flata])
    ctx.actions.run(
        executable = aapt2,
        arguments = [args],
        inputs = res_files,
        outputs = [flata],
        mnemonic = "Aapt2Compile",
        progress_message = "Compiling Android resources of %{label}",
    )
    return flata

def _android_maven_import_impl(ctx):
    resources = []
    native_libs = []
    native_symbols = []
    static_libs = []
    assets = []
    include_dirs = {}
    for f in ctx.files.prefab_headers:
        include_dirs[f.path[:f.path.find("/include/") + len("/include")]] = True
    if ctx.file.manifest:
        aar_root = _dirname(ctx.file.manifest.path)
        flata = None
        if ctx.files.res:
            flata = compile_resources(ctx, ctx.file._aapt2, ctx.label.name, aar_root + "/res", ctx.files.res)
        resources.append(struct(
            package = ctx.attr.aar_package,
            flata = flata,
            r_txt = ctx.files.r_txt[0] if ctx.files.r_txt else None,
            manifest = ctx.file.manifest,
        ))
        react_native = ":".join(ctx.attr.coordinate.split(":")[:2]) in _REACT_NATIVE_NATIVE_ARTIFACTS
        for f in ctx.files.native_libs:
            native_libs.append(struct(abi = f.dirname.rsplit("/", 1)[1], file = f, react_native = react_native))
        for f in ctx.files.native_symbols:
            native_symbols.append(struct(abi = f.dirname.rsplit("/", 1)[1], file = f))
        for f in ctx.files.static_libs:
            static_libs.append(struct(abi = f.dirname.rsplit("/", 1)[1].removeprefix("android."), file = f))
        for f in ctx.files.assets:
            assets.append(struct(path = f.path[len(aar_root) + len("/assets/"):], file = f))

    # JavaInfo is for interop with rules_java targets that depend on an artifact directly.
    java_deps = [d[JavaInfo] for d in ctx.attr.deps if JavaInfo in d]
    java_exports = [d[JavaInfo] for d in ctx.attr.exports if JavaInfo in d]
    java_infos = [
        JavaInfo(output_jar = jar, compile_jar = jar, deps = java_deps, exports = java_exports)
        for jar in ctx.files.jars
    ]
    providers = [
        DefaultInfo(files = depset(ctx.files.jars)),
        merge_android_infos(
            deps = ctx.attr.deps,
            exports = ctx.attr.exports,
            resources = resources,
            native_libs = native_libs,
            native_symbols = native_symbols,
            static_libs = static_libs,
            assets = assets,
            cc_headers = ctx.files.prefab_headers,
            cc_include_dirs = include_dirs.keys(),
            jars = ctx.files.jars,
            proguard_specs = [struct(file = f, path = f.path) for f in ctx.files.proguard_specs],
        ),
    ]
    if java_infos:
        providers.append(java_common.merge(java_infos))
    elif java_deps:
        # Coordinates like androidx.annotation:annotation only redirect to a platform artifact;
        # forwarding keeps their dependents' classpath what Gradle would give them.
        providers.append(java_common.merge(java_exports or java_deps))
    return providers

android_maven_import = rule(
    implementation = _android_maven_import_impl,
    doc = "One artifact from an `android_maven_repository`; generated by the repository rule, not written by hand.",
    attrs = {
        "aar_package": attr.string(doc = "Java package from the AAR manifest; its R class is generated in that package."),
        "assets": attr.label_list(allow_files = True),
        "coordinate": attr.string(doc = "Maven coordinate, for diagnostics."),
        "deps": attr.label_list(providers = [[JavaInfo], [AndroidLibraryInfo]], doc = "Runtime dependencies."),
        "exports": attr.label_list(providers = [[JavaInfo], [AndroidLibraryInfo]], doc = "The API subset of `deps`."),
        "jars": attr.label_list(allow_files = [".jar"]),
        "manifest": attr.label(allow_single_file = True),
        "native_libs": attr.label_list(allow_files = [".so"]),
        "native_symbols": attr.label_list(allow_files = [".sym"], doc = "Symbol tables of `native_libs`, from the AAR's unstripped prefab/ copies."),
        "prefab_headers": attr.label_list(allow_files = True),
        "proguard_specs": attr.label_list(allow_files = True, doc = "The AAR's consumer proguard.txt."),
        "r_txt": attr.label_list(allow_files = True),
        "res": attr.label_list(allow_files = True),
        "static_libs": attr.label_list(allow_files = [".a"], doc = "The AAR's prefab/ static libraries, `<module>/libs/android.<abi>/lib*.a`."),
        "_aapt2": attr.label(
            default = "@rn_android_sdk//:aapt2",
            allow_single_file = True,
            cfg = "exec",
        ),
    },
)
