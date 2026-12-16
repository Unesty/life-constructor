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
#include <string>
#include <vector>
#include <cstdio>

// the CLI's file-access factory - a global-scope function in the
// compiler lib (ast_parse.cpp), not inside namespace das; nullptr means
// "plain filesystem access" (no .das_project file in this project)
das::FileAccessPtr get_file_access ( char *pak );

namespace onetri_host {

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
                      bool jit, const std::vector<std::string> &tail ) {
    using namespace das;
    // the daslang CLI registration order: builtins, Initialize
    register_builtin_modules();
    setDasRoot(dasroot);

    TextWriter tout;
    auto access = get_file_access(nullptr);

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
        bool ok = require_dynamic_modules(access, dasroot, "", loadModules, tout);
        if (origcwd[0]) onetri_chdir(origcwd);
        if (ok == false) {
            fprintf(stderr, "HOST ERROR: dynamic module initialization failed\n%s", tout.str().c_str());
            return 1;
        }
    }
    Module::Initialize();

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
        tail.push_back(a);
    }
    if (dasroot.empty()) {
        // default: the host's parent directory (sdk/bin/onetri -> sdk/;
        // zip layout bin/onetri -> the zip root with daslib/modules)
        std::string d = onetri_host::exe_dir();
        size_t s = d.rfind('/');
        dasroot = s == std::string::npos ? std::string(".") : d.substr(0, s);
    }
    int rc = onetri_host::run_game(dasroot, script, jit, tail);
    das::Module::Shutdown(true, true);
    return rc;
}
