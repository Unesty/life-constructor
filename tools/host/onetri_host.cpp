// ------------------------------------------------------------------------
// OneTri ENGINE HOST - the compiled engine executable (PLAN ADDENDUM #8).
//
// THE ARCHITECTURE RULE (absolute, PLAN #7/#8): the engine ships as a
// COMPILED EXECUTABLE, and the plain-text .das scripts are loaded BY IT
// at runtime and executed through its runtime - the interpreter (the
// default engine) or the built-in LLVM JIT (-jit, injected the same way
// the daslang CLI does). This host IS that executable: a thin launcher
// linking the daslang runtime shared libraries (the same closure the
// stock daslang launcher uses), which
//   - registers the builtin modules and points the runtime at the das
//     root (native modules load lazily from modules/*/.shared_module
//     ELFs through their .das_module descriptor scripts - the host
//     compiles and runs those descriptors BEFORE the entry script,
//     exactly like the stock daslang launcher);
//   - compiles the ENTRY SCRIPT from disk (engine/app.das by default),
//   - simulates it and runs main(), passing the arguments after "--"
//     to the script's own CLI parser,
//   - reports compile/simulate/eval failures loudly (exit 1).
// The scripts are data for this executable: nothing from the game tree
// is baked into the binary.
//
// Usage: onetri [-script PATH] [-dasroot PATH] [-jit] [-- game args...]
//   -script PATH   the entry script (default engine/app.das)
//   -dasroot PATH  the das root (default: the host's parent directory -
//                  sdk/ in the workspace, the zip root in the release)
//   -jit           run the script through the built-in LLVM JIT
//   -imgui         load the ImGui modules even for a non-chat entry script
//   -no-imgui      do not load the ImGui modules (default for game/maze)
// ------------------------------------------------------------------------
#include "daScript/daScript.h"
#include "daScript/misc/sysos.h"
#include "daScript/simulate/aot_builtin.h"
#include "daScript/misc/das_common.h"
#include "daScript/ast/ast_serializer.h"
#include "daScript/ast/dyn_modules.h"

#if defined(_WIN32)
#  ifndef NOMINMAX
#    define NOMINMAX
#  endif
#  include <windows.h>
#  include <direct.h>
#  define onetri_getcwd _getcwd
#  define onetri_chdir _chdir
#elif defined(__APPLE__)
#  include <mach-o/dyld.h>
#  include <unistd.h>
#  include <limits.h>
#  define onetri_getcwd getcwd
#  define onetri_chdir chdir
#else
#  include <unistd.h>
#  define onetri_getcwd getcwd
#  define onetri_chdir chdir
#endif
#if !defined(_WIN32)
#  include <dlfcn.h>
#endif
#include <sys/stat.h>
#include <climits>
#include <cstdlib>
#include <string>
#include <vector>
#include <cstdio>

// the CLI's file-access factory - a global-scope function in the
// compiler lib (ast_parse.cpp), not inside namespace das; nullptr means
// "plain filesystem access" (no .das_project file in this project)
das::FileAccessPtr get_file_access ( char *pak );

namespace onetri_host {

static bool file_exists ( const std::string &path ) {
#if defined(_WIN32)
    struct _stat st;
    return _stat(path.c_str(), &st) == 0;
#else
    struct stat st;
    return stat(path.c_str(), &st) == 0;
#endif
}

static bool is_absolute_path ( const std::string &p ) {
    if (p.empty()) return false;
    if (p[0] == '/' || p[0] == '\\') return true;
    return p.size() > 2 && p[1] == ':';
}

static std::string slash_path ( std::string p ) {
    for (auto &c : p) if (c == '\\') c = '/';
    return p;
}

static std::string absolute_path ( const std::string &p ) {
#if defined(_WIN32)
    char buf[_MAX_PATH];
    if (_fullpath(buf, p.c_str(), _MAX_PATH)) return std::string(buf);
#else
    char buf[PATH_MAX];
    if (realpath(p.c_str(), buf)) return std::string(buf);
#endif
    return p;
}

static bool path_is_within ( const std::string &path, const std::string &dir ) {
    std::string p = slash_path(absolute_path(path));
    std::string d = slash_path(absolute_path(dir));
    while (d.size() > 1 && d.back() == '/') d.pop_back();
    return p == d || p.rfind(d + "/", 0) == 0;
}

static bool path_has_dir ( const std::string &path, const std::string &dir ) {
    std::string p = slash_path(path);
    return p == dir || p.rfind(dir + "/", 0) == 0 ||
           p.find("/" + dir + "/") != std::string::npos;
}

// A direct `bin/onetri` invocation may use any working directory.  Keep
// explicit paths that exist relative to the caller, and otherwise resolve
// script paths (notably the default engine/app.das) from the runtime root.
static std::string resolve_script_path ( const std::string &dasroot,
                                         const std::string &script,
                                         bool &from_dasroot ) {
    from_dasroot = false;
    if (script.empty() || is_absolute_path(script) || file_exists(script)) {
        return script;
    }
    std::string candidate = dasroot + "/" + script;
    if (file_exists(candidate)) {
        from_dasroot = true;
        return candidate;
    }
    return script;
}

static std::string exe_dir();

// The official bundle's shared modules have a RUNPATH into their own
// glfw_dyn directory, but a pruned/relocated module directory can fall back
// to an older system libglfw that lacks the IME entry points.  Loading the
// bundled ABI library first makes every later module resolve its SONAME
// (libglfw.so.3 / libglfw.3.dylib) to the matching runtime.
static void preload_bundled_glfw ( const std::string &dasroot ) {
    std::string dir = dasroot + "/lib/";
#if defined(_WIN32)
    const char *names[] = { "glfw3.dll" };
    dir = exe_dir() + "/";
#elif defined(__APPLE__)
    const char *names[] = { "libglfw.3.dylib", "libglfw.dylib" };
#else
    const char *names[] = { "libglfw.so.3", "libglfw.so.3.5", "libglfw.so" };
#endif
    for (const char *name : names) {
        std::string path = dir + name;
        if (!file_exists(path)) continue;
#if defined(_WIN32)
        if (LoadLibraryA(path.c_str())) return;
#else
        if (dlopen(path.c_str(), RTLD_NOW | RTLD_GLOBAL)) return;
#endif
    }
}

static std::string exe_dir() {
#if defined(_WIN32)
    char buf[MAX_PATH];
    DWORD n = GetModuleFileNameA(nullptr, buf, MAX_PATH);
    if (n == 0 || n >= MAX_PATH) return std::string(".");
    std::string p(buf, n);
#elif defined(__APPLE__)
    char buf[PATH_MAX];
    uint32_t n = sizeof(buf);
    if (_NSGetExecutablePath(buf, &n) != 0) return std::string(".");
    std::string p(buf);
#else
    char buf[4096];
    ssize_t n = readlink("/proc/self/exe", buf, sizeof(buf) - 1);
    if (n <= 0) return std::string(".");
    buf[n] = 0;
    std::string p(buf);
#endif
    size_t s = p.find_last_of("/\\");
    return s == std::string::npos ? std::string(".") : p.substr(0, s);
}

static void report_errors(const das::ProgramPtr &program) {
    for (auto &err : program->errors) {
        fprintf(stderr, "%s\n", das::reportError(err.at, err.what, err.extra, err.fixme, err.cerr).c_str());
    }
}


static int run_game ( const std::string &dasroot, const std::string &script,
                      bool jit, bool load_imgui,
                      const std::vector<std::string> &tail ) {
    using namespace das;
    // the daslang CLI registration order: builtins, Initialize
    register_builtin_modules();
    setDasRoot(dasroot);
    preload_bundled_glfw(dasroot);

    TextWriter tout;
    auto access = get_file_access(nullptr);
    bool modules_ok = true;

    // dynamic modules: the OFFICIAL embedding API (daScript/ast/dyn_modules.h)
    // scans <dasroot>/modules/*/.das_module descriptors and runs their
    // initialize() - registering the .shared_module ELFs (glfw/opengl/...)
    // and the native source paths, exactly like the stock launcher. The
    // descriptor paths are dasroot-relative and dlopen resolves them
    // against the CWD, so the registration runs from the das root; the
    // registrations themselves are global and survive the chdir back.
    {
        char origcwd[4096];
        if (onetri_getcwd(origcwd, sizeof(origcwd)) == nullptr) origcwd[0] = 0;
        if (onetri_chdir(dasroot.c_str()) != 0) {
            fprintf(stderr, "HOST ERROR: cannot chdir to the das root %s\n", dasroot.c_str());
            return 1;
        }
        std::vector<std::string> loadModules;
        std::vector<std::string> disabledModules;
        // The game and maze are plain OpenGL applications; only the chat
        // front-end uses ImGui.  Do not let the optional chat UI decide
        // whether the game can start.
        if (!load_imgui) disabledModules.push_back("dasImgui");
        bool ok = require_dynamic_modules(access, dasroot, "", loadModules,
                                           disabledModules, tout);
        if (origcwd[0]) onetri_chdir(origcwd);
        modules_ok = ok;
        if (!modules_ok) {
            fprintf(stderr, "HOST ERROR: dynamic module initialization failed\n%s", tout.str().c_str());
        }
    }
    // Initialize even after a descriptor failure: the module environment is
    // then balanced by the single Shutdown in main(), instead of tripping
    // the runtime's g_envTotal atexit guard.
    Module::Initialize();
    if (!modules_ok) return 1;

    ModuleFileCache moduleCache;
    ModuleGroup dummyGroup;
    CodeOfPolicies policies;
    policies.persistent_heap = true;
    moduleCache.install(ModuleFileCache::defaultPath(script, "", ""),
                        ModuleFileCache::defaultPath(script, "", ""), false);
    if (jit) {
        // exactly how the daslang CLI injects the JIT support module
        // (see daScriptC.h on das_fileaccess_add_extra_module); the LLVM
        // machinery itself resolves through <dasroot>/modules/dasLLVM
        access->addExtraModule("just_in_time", dasroot + "/daslib/just_in_time.das");
    }
    std::vector<char *> av;
    av.push_back((char *)"onetri");
    av.push_back((char *)script.c_str());
    av.push_back((char *)"--");
    for (auto &a : tail) av.push_back((char *)a.c_str());
    setCommandLineArguments(int(av.size()), av.data());

    auto program = compileDaScript(script, access, tout, dummyGroup, policies);
    if (!program) {
        fprintf(stderr, "HOST ERROR: failed to compile %s\n%s", script.c_str(), tout.str().c_str());
        return 1;
    }
    if (program->failed()) {
        report_errors(program);
        return 1;
    }
    auto pctx = SimulateWithErrReport(program, tout);
    if (!pctx) {
        fprintf(stderr, "HOST ERROR: failed to simulate %s\n", script.c_str());
        return 1;
    }
    auto fn = pctx->findFunction("main");
    if (!fn) {
        fprintf(stderr, "HOST ERROR: main() not found in %s\n", script.c_str());
        return 1;
    }
    pctx->restart();
    pctx->evalWithCatch(fn, nullptr);
    if (auto ex = pctx->getException()) {
        fprintf(stderr, "EXCEPTION: %s at %s\n", ex, pctx->exceptionAt.describe().c_str());
        return 1;
    }
    return 0;
}

} // namespace onetri_host

int main ( int argc, char **argv ) {
    std::string script = "engine/app.das";
    std::string dasroot;
    bool jit = false;
    bool force_imgui = false;
    bool force_no_imgui = false;
    std::vector<std::string> tail;
    bool after_dd = false;
    for (int i = 1; i < argc; ++i) {
        std::string a = argv[i];
        if (!after_dd && a == "--") { after_dd = true; continue; }
        if (!after_dd && a == "-script") {
            if (i + 1 >= argc) { fprintf(stderr, "HOST ERROR: -script needs a value\n"); return 2; }
            script = argv[++i];
            continue;
        }
        if (!after_dd && a == "-dasroot") {
            if (i + 1 >= argc) { fprintf(stderr, "HOST ERROR: -dasroot needs a value\n"); return 2; }
            dasroot = argv[++i];
            continue;
        }
        if (!after_dd && a == "-jit") { jit = true; continue; }
        if (!after_dd && a == "-imgui") { force_imgui = true; continue; }
        if (!after_dd && a == "-no-imgui") { force_no_imgui = true; continue; }
        tail.push_back(a);
    }
    if (dasroot.empty()) {
        // default: the host's parent directory (sdk/bin/onetri -> sdk/;
        // zip layout bin/onetri -> the zip root with daslib/modules)
        std::string d = onetri_host::exe_dir();
        size_t s = d.rfind('/');
        dasroot = s == std::string::npos ? std::string(".") : d.substr(0, s);
    }
    bool run_from_dasroot = false;
    script = onetri_host::resolve_script_path(dasroot, script, run_from_dasroot);
    // A direct bin/onetri call from another directory should behave like the
    // launcher: the runtime root supplies scripts and their data (sounds,
    // models, chat state).  An existing caller-relative script keeps the
    // caller's working directory.
    if (onetri_host::path_is_within(script, dasroot)) run_from_dasroot = true;
    if (run_from_dasroot) script = onetri_host::absolute_path(script);
    if (run_from_dasroot && onetri_chdir(dasroot.c_str()) != 0) {
        fprintf(stderr, "HOST ERROR: cannot chdir to the das root %s\n", dasroot.c_str());
        return 1;
    }
    bool load_imgui = onetri_host::path_has_dir(script, "chat");
    if (force_imgui) load_imgui = true;
    if (force_no_imgui) load_imgui = false;
    int rc = onetri_host::run_game(dasroot, script, jit, load_imgui, tail);
    das::Module::Shutdown(true, true);
    return rc;
}
