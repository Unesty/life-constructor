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
// Usage: onetri [--help] [-script PATH] [-dasroot PATH] [-jit]
//               [-- game args...]
//        daslang script.das [args]       (bin/daslang compatibility alias)
//   -h/--help     print the host option summary and exit
//   -script PATH  the entry script (default engine/app.das)
//   -dasroot PATH  compatibility spelling accepted only when PATH is the
//                  host's own runtime root; arbitrary roots are rejected
//   -workspace PATH accepted only when PATH is the host's protected project
//                  root; arbitrary workspaces are rejected
//   -jit           run the script through the built-in LLVM JIT
//   -compile-only  compile the entry script without running main()
//   -sandbox-run/-sandbox-move/-sandbox-engine force a sandbox profile
//   -trusted-engine/-trusted-chat are accepted only for their exact
//                  protected entry points; every other path is downgraded
// ------------------------------------------------------------------------
#include "daScript/daScript.h"
#include "daScript/misc/sysos.h"
#include "daScript/simulate/aot_builtin.h"
#include "daScript/misc/das_common.h"
#include "daScript/ast/ast_serializer.h"
#include "daScript/ast/dyn_modules.h"
#include "daScript/simulate/fs_file_info.h"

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
#include <cstdio>
#include <filesystem>
#include <set>
#include <algorithm>
#include <cctype>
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

static bool regular_file_exists ( const std::string &path ) {
    if (path.empty()) return false;
#if defined(_WIN32)
    struct _stat st;
    if (_stat(path.c_str(), &st) != 0) return false;
    return (st.st_mode & _S_IFREG) != 0;
#else
    struct stat st;
    if (stat(path.c_str(), &st) != 0) return false;
    return S_ISREG(st.st_mode);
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


// ---------------------------------------------------------------------------
// Sandbox policy
// ---------------------------------------------------------------------------
// The host has three execution profiles.  Trusted profiles are selected only
// for the exact protected entry points (engine/app.das, maze/app.das,
// chat/app.das, chat/bench_turn.das, chat/tests/run_chat_tests.das); every
// other script is untrusted by default.  Untrusted scripts get:
//   * a dynamic-module allowlist (run/move: none, engine: OpenGL/GLSL/StbImage
//     only for the private renderer);
//   * a FileAccess policy that resolves `require` through the normal daslang
//     resolver first, then checks the *resolved target* against an allowlist;
//   * no filesystem/network/process modules, no unsafe blocks, no arbitrary
//     annotations/options, bounded heap/stack.
//
// The engine profile redirects `engine/api.das` to engine/sandbox_api.das,
// which exposes only the headless one-triangle API.  This is what makes the
// triangle-only/no-extra-window rule a runtime boundary, not a prompt hint.

enum class HostProfile {
    Auto,
    TrustedEngine,
    TrustedChat,
    SandboxRun,
    SandboxMove,
    SandboxEngine
};

static bool profile_is_sandbox ( HostProfile p ) {
    return p == HostProfile::SandboxRun || p == HostProfile::SandboxMove
        || p == HostProfile::SandboxEngine;
}

static std::string normalize_lexical ( const std::string &input ) {
    std::string p = input;
    for (auto &c : p) if (c == '\\') c = '/';
    bool absolute = !p.empty() && p[0] == '/';
    std::vector<std::string> parts;
    size_t i = 0;
    while (i <= p.size()) {
        size_t j = p.find('/', i);
        if (j == std::string::npos) j = p.size();
        std::string part = p.substr(i, j - i);
        if (part.empty() || part == ".") {
            // skip
        } else if (part == "..") {
            if (!parts.empty() && parts.back() != "..") parts.pop_back();
            else if (!absolute) parts.push_back(part);
        } else {
            parts.push_back(part);
        }
        if (j == p.size()) break;
        i = j + 1;
    }
    std::string out = absolute ? "/" : "";
    for (size_t k = 0; k < parts.size(); ++k) {
        if (k) out += "/";
        out += parts[k];
    }
    if (out.empty()) out = absolute ? "/" : ".";
    return out;
}

static std::string canonical_path ( const std::string &p ) {
    if (p.empty()) return p;
#if defined(_WIN32)
    char buf[_MAX_PATH];
    if (_fullpath(buf, p.c_str(), _MAX_PATH)) return normalize_lexical(buf);
#else
    char buf[PATH_MAX];
    if (realpath(p.c_str(), buf)) return normalize_lexical(buf);
#endif
    return normalize_lexical(p);
}

static std::string path_relative_to ( const std::string &base,
                                      const std::string &path ) {
    std::string b = canonical_path(base);
    std::string p = canonical_path(path);
    while (b.size() > 1 && b.back() == '/') b.pop_back();
    if (p == b) return ".";
    if (p.rfind(b + "/", 0) == 0) return p.substr(b.size() + 1);
    return "";
}

static bool rel_has_prefix ( const std::string &rel, const std::string &prefix ) {
    if (rel == prefix) return true;
    return rel.rfind(prefix + "/", 0) == 0;
}

// Files the model may create/modify: scripts/ (ordinary programs) and
// games/ (headless engine games) only.  This is intentionally stricter than
// tool_safe_rel: source, runtime data, build and release trees are read-only.
// The chat tool enforces the same policy for write/run; the host uses it when
// deciding whether one sandboxed helper module may require another.
static bool rel_is_model_writable ( const std::string &rel ) {
    if (rel.empty() || rel == ".") return false;
    if (rel == "scripts" || rel_has_prefix(rel, "scripts")) return true;
    if (rel == "games" || rel_has_prefix(rel, "games")) return true;
    return false;
}

// Pure source modules that untrusted run/move code may require.  The
// resolved-path check in allow_untrusted() is still required; a same-named
// file in scripts/ is not a substitute for the SDK module.
static const std::set<std::string> & sandbox_safe_modules () {
    static const std::set<std::string> modules = {
        "strings_boost", "utf8_utils", "json", "base64", "random", "result"
    };
    return modules;
}

class SandboxFileAccess : public das::FsFileAccess {
    std::string workspace_;
    std::string dasroot_;
    std::string entry_;
    HostProfile profile_;
    bool trace_ = false;
    // Annotation/option callbacks identify a module by its declared or
    // inferred name, not by path.  Remember which names belong to trusted
    // runtime files and which belong to model-written files; a model must
    // not be able to gain trust by declaring `module render` or similar.
    mutable std::set<std::string> trusted_module_names_;
    mutable std::set<std::string> untrusted_module_names_;
    // Names of model helper modules that passed the resolved-path check.
    // isModuleAllowed() sees only the requiring file, so it must use this
    // set rather than trying to infer the required module's path.
    mutable std::set<std::string> allowed_model_modules_;
    // Every native/builtin module name that exists in this host.  A model
    // helper with one of these names could be resolved to the native
    // module by the compiler even when a same-named .das file exists.
    std::set<std::string> native_modules_;
    // getModuleInfo() uses FsFileAccess' include resolver internally for
    // require paths.  This flag lets getIncludeFileName distinguish that
    // internal call from a real textual `include`.
    mutable bool in_module_info_ = false;

    void note_module_names ( const std::string &file, bool trusted ) const {
        if (file.empty()) return;
        auto &names = trusted ? trusted_module_names_ : untrusted_module_names_;
        std::string base = file;
        size_t slash = base.find_last_of("/\\");
        if (slash != std::string::npos) base = base.substr(slash + 1);
        if (base.size() > 4 && base.compare(base.size() - 4, 4, ".das") == 0) {
            base.resize(base.size() - 4);
        }
        if (!base.empty()) names.insert(base);
        FILE *f = fopen(file.c_str(), "rb");
        if (!f) return;
        char line[2048];
        while (fgets(line, sizeof(line), f)) {
            std::string text(line);
            size_t i = 0;
            while (i < text.size() && (text[i] == ' ' || text[i] == '\t')) ++i;
            if (text.compare(i, 7, "module ") != 0) continue;
            i += 7;
            while (i < text.size() && (text[i] == ' ' || text[i] == '\t')) ++i;
            size_t j = i;
            while (j < text.size() && text[j] != ' ' && text[j] != '\t'
                   && text[j] != ';' && text[j] != '\r' && text[j] != '\n') ++j;
            if (j > i) names.insert(text.substr(i, j - i));
        }
        fclose(f);
    }

    std::string canonical_target ( const std::string &file ) const {
        if (file.empty()) return "";
        if (onetri_host::is_absolute_path(file)) return canonical_path(file);
        // FsFileAccess normally returns absolute paths for file-path requires,
        // but native modules can produce a relative placeholder.  Resolve
        // against the same roots the runtime uses, preferring real files.
        std::string candidates[3] = {
            dasroot_ + "/" + file,
            workspace_ + "/" + file,
            file
        };
        for (auto &candidate : candidates) {
#if defined(_WIN32)
            struct _stat st;
            if (_stat(candidate.c_str(), &st) == 0) return canonical_path(candidate);
#else
            struct stat st;
            if (stat(candidate.c_str(), &st) == 0) return canonical_path(candidate);
#endif
        }
        return canonical_path(candidates[0]);
    }

    bool is_trusted_context ( const std::string &from ) const {
        // A model-declared module name always stays untrusted, even if it
        // collides with a runtime name (e.g. `module render`).
        if (untrusted_module_names_.count(from)) return false;
        if (trusted_module_names_.count(from)) return true;
        // An empty context is how the annotation callbacks report the
        // entry module.  It is model-written in every sandbox profile;
        // treating it as trusted would let entry-point options/unsafe
        // settings escape the sandbox.
        if (from.empty()) return false;
        // The compiler passes module names rather than paths for some
        // runtime modules.  Only the well-known builtins are trusted without
        // having been resolved through getModuleInfo first.
        if (from == "builtin" || from == "$") return true;
        if (from.find('/') == std::string::npos
            && from.find('\\') == std::string::npos
            && from.find(':') == std::string::npos) return false;
        std::string f = canonical_target(from);
        if (f == entry_) return false;
        // Only the protected project tree and the runtime root are
        // trusted.  A model-writable workspace copy of daslib/ or modules/
        // must never become a source of trusted code.
        std::string wr = path_relative_to(workspace_, f);
        if (!wr.empty() && rel_has_prefix(wr, "engine")) return true;
        std::string dr = path_relative_to(dasroot_, f);
        if (!dr.empty()) {
            if (rel_has_prefix(dr, "engine") || rel_has_prefix(dr, "daslib")
                || rel_has_prefix(dr, "modules")) return true;
        }
        return false;
    }

    // Annotation/unsafe/option callbacks use "" for the entry module when
    // it has no `module` declaration.  That is untrusted in a sandbox even
    // though an empty require-from value means a runtime module.
    bool is_trusted_callback_context ( const std::string &from ) const {
        if (from.empty()) return false;
        return is_trusted_context(from);
    }

    bool is_model_file ( const std::string &target ) const {
        std::string rel = path_relative_to(workspace_, target);
        if (rel.empty()) return false;
        return rel_is_model_writable(rel);
    }

    bool is_forbidden_runtime_target ( const std::string &target ) const {
        if (target.empty()) return false;  // synthetic builtin module
        // Trusted files in a sandbox may only pull in the runtime closure
        // they actually need.  This is a path allowlist, not a denylist:
        // model-writable scripts/games, chat sources, build/release trees
        // and arbitrary files outside the package roots are all rejected.
        // Runtime libraries are trusted only in the runtime root.  The
        // project root contributes the protected engine tree; model-owned
        // scripts/games are handled separately and never become trusted.
        std::string dr = path_relative_to(dasroot_, target);
        if (!dr.empty()) {
            if (rel_has_prefix(dr, "daslib")) return false;
            if (rel_has_prefix(dr, "engine")) return false;
            if (rel_has_prefix(dr, "modules")) {
                if (rel_has_prefix(dr, "modules/dasOpenGL")
                    || rel_has_prefix(dr, "modules/dasGlsl")
                    || rel_has_prefix(dr, "modules/dasStbImage")) return false;
                return true;
            }
            return true;
        }
        std::string wr = path_relative_to(workspace_, target);
        if (!wr.empty()) {
            if (rel_has_prefix(wr, "engine")) return false;
            return true;
        }
        return true;
    }

    std::string engine_api_path () const {
        std::string p = canonical_path(workspace_ + "/engine/api.das");
        if (!onetri_host::file_exists(p)) {
            std::string alt = canonical_path(dasroot_ + "/engine/api.das");
            if (onetri_host::file_exists(alt)) return alt;
        }
        return p;
    }

    std::string sandbox_api_path () const {
        std::string p = canonical_path(workspace_ + "/engine/sandbox_api.das");
        if (!onetri_host::file_exists(p)) {
            std::string alt = canonical_path(dasroot_ + "/engine/sandbox_api.das");
            if (onetri_host::file_exists(alt)) return alt;
        }
        return p;
    }

    bool allow_untrusted ( const std::string &req, const std::string &from,
                           das::ModuleInfo &info ) const {
        const std::string &mod = info.moduleName;
        // Only the exact builtin requests are exempt from the resolved-path
        // check.  A model-created `math.das` must not be able to masquerade
        // as the builtin module.
        if (req == "$" || req == "math" || req == "strings") return true;
        const auto &safe_modules = sandbox_safe_modules();
        std::string target = canonical_target(info.fileName);
        if (safe_modules.count(mod)) {
            std::string rel = path_relative_to(dasroot_, target);
            if (rel == "daslib/" + mod + ".das"
                && regular_file_exists(target)) return true;
            return false;
        }
        if (profile_ == HostProfile::SandboxEngine) {
            if (target == engine_api_path()) {
                info.moduleName = "api";
                info.fileName = sandbox_api_path();
                info.importName = "";
                return true;
            }
            if (target == sandbox_api_path()) {
                info.moduleName = "sandbox_api";
                return true;
            }
        }
        // Helper modules written by the model itself.  They remain in the
        // same sandbox; protected source/runtime trees are never reachable.
        if (profile_ != HostProfile::SandboxMove && !target.empty()
            && target.size() > 4
            && target.compare(target.size() - 4, 4, ".das") == 0
            && is_model_file(target)
            && regular_file_exists(target)) {
            // Builtin modules are reported with a synthetic .das path next
            // to the requiring script (for example scripts/fio_core.das).
            // Without the existence check that fake path made every
            // builtin (fio_core/rtti_core/ast_core/jit/...) look like a
            // model helper and opened the whole system API.  A real file
            // with a native module's name is not safe either: the
            // resolver may load the native module instead of the file.
            if (native_modules_.count(mod)) return false;
            return true;
        }
        return false;
    }

    std::string getIncludeFileName ( const std::string &fileName,
                                     const std::string &incFileName ) const override {
        std::string resolved =
            das::FsFileAccess::getIncludeFileName(fileName, incFileName);
        if (in_module_info_) {
            // Internal resolution of a `require`; getModuleInfo applies the
            // actual allowlist after the base resolver returns.
            return resolved;
        }
        if (resolved.empty()) return resolved;
        std::string target = canonical_path(resolved);
        bool trusted = is_trusted_context(fileName);
        bool allowed = false;
        if (trusted) {
            // Trusted runtime modules may include their own neighbouring
            // files (for example opengl.das -> opengl_const.das), but not
            // arbitrary model-writable files or protected project trees.
            std::string wr = path_relative_to(workspace_, target);
            std::string dr = path_relative_to(dasroot_, target);
            allowed = (!wr.empty() && rel_has_prefix(wr, "engine"))
                || (!dr.empty() && (rel_has_prefix(dr, "engine")
                     || rel_has_prefix(dr, "daslib")
                     || rel_has_prefix(dr, "modules")));
        } else {
            // Untrusted code may only include model-owned .das files.
            // This blocks both `include` traversal out of the workspace
            // and textual inclusion of protected project sources.
            std::string rel = path_relative_to(workspace_, target);
            allowed = !rel.empty() && rel_is_model_writable(rel)
                && target.size() > 4
                && target.compare(target.size() - 4, 4, ".das") == 0
                && regular_file_exists(target);
        }
        if (trace_) {
            fprintf(stderr,
                    "SANDBOX INCLUDE %s from=[%s] inc=[%s] target=[%s] trusted=%d\n",
                    allowed ? "ALLOW" : "DENY", fileName.c_str(),
                    incFileName.c_str(), target.c_str(), int(trusted));
        }
        if (!allowed) return "";
        return resolved;
    }

public:
    SandboxFileAccess ( const std::string &workspace, const std::string &dasroot,
                        const std::string &entry, HostProfile profile,
                        const std::set<std::string> &native_modules ) {
        workspace_ = canonical_path(workspace);
        dasroot_ = canonical_path(dasroot);
        entry_ = canonical_path(entry);
        profile_ = profile;
        native_modules_ = native_modules;
        trace_ = getenv("ONETRI_SANDBOX_TRACE") != nullptr;
        trusted_module_names_.insert("builtin");
        trusted_module_names_.insert("$");
        trusted_module_names_.insert("math");
        trusted_module_names_.insert("strings");
        // The entry script is always untrusted in a sandbox profile.  Its
        // declared/inferred module names are recorded before any require is
        // resolved so a collision with a trusted module cannot grant trust.
        note_module_names(entry_, false);
        createFileSystems();
    }

    das::ModuleInfo getModuleInfo ( const std::string &req,
                                    const std::string &from ) const override {
        in_module_info_ = true;
        das::ModuleInfo info = das::FsFileAccess::getModuleInfo(req, from);
        in_module_info_ = false;
        bool trusted = is_trusted_context(from);
        bool allowed = false;
        if (trusted) {
            std::string target = canonical_target(info.fileName);
            allowed = !is_forbidden_runtime_target(target);
        } else {
            allowed = allow_untrusted(req, from, info);
        }
        if (allowed && !info.moduleName.empty()) {
            std::string target = canonical_target(info.fileName);
            if (is_model_file(target)) {
                untrusted_module_names_.insert(info.moduleName);
                if (!native_modules_.count(info.moduleName)) {
                    allowed_model_modules_.insert(info.moduleName);
                }
                note_module_names(target, false);
            } else if (req != "$" && req != "math" && req != "strings") {
                std::string wr = path_relative_to(workspace_, target);
                std::string dr = path_relative_to(dasroot_, target);
                if ((!wr.empty() && rel_has_prefix(wr, "engine"))
                    || (!dr.empty() && (rel_has_prefix(dr, "engine")
                     || rel_has_prefix(dr, "daslib")
                     || rel_has_prefix(dr, "modules")))) {
                    trusted_module_names_.insert(info.moduleName);
                    note_module_names(target, true);
                }
            }
        }
        if (trace_) {
            fprintf(stderr,
                    "SANDBOX %s req=[%s] from=[%s] mod=[%s] file=[%s] import=[%s] trusted=%d ws=[%s] entry=[%s]\n",
                    allowed ? "ALLOW" : "DENY", req.c_str(), from.c_str(),
                    info.moduleName.c_str(), info.fileName.c_str(),
                    info.importName.c_str(), int(trusted), workspace_.c_str(),
                    entry_.c_str());
        }
        if (!allowed) {
            info.moduleName = "";
            info.fileName = "";
            info.importName = "";
            info.extraDepModule = false;
        }
        return info;
    }

    bool isModuleAllowed ( const std::string &mod,
                           const std::string &filename ) const override {
        if (trace_) {
            fprintf(stderr, "SANDBOX isModuleAllowed mod=[%s] from=[%s]\n",
                    mod.c_str(), filename.c_str());
        }
        if (is_trusted_callback_context(filename)) {
            static const std::set<std::string> forbidden_native = {
                "dashv", "hv", "openai", "openai_chat", "openai_common",
                "openai_models", "openai_audio", "openai_images",
                "openai_vision", "openai_completions", "openai_embeddings",
                "openai_moderations", "audio", "glfw", "llvm", "live",
                "clipboard", "imgui", "imgui_app", "vulkan", "sqlite",
                "terminal", "stddlg", "crypto", "network", "sockets"
            };
            return forbidden_native.count(mod) == 0;
        }
        // Untrusted code gets an allowlist, not a denylist.  The resolved
        // path checks live in getModuleInfo(); this callback answers the
        // separate question "may this module name be loaded at all?".
        if (mod == "$" || mod == "math" || mod == "strings") return true;
        if (sandbox_safe_modules().count(mod)) return true;
        if (profile_ == HostProfile::SandboxEngine
            && (mod == "api" || mod == "sandbox_api")) return true;
        if (allowed_model_modules_.count(mod)) return true;
        if (trace_) {
            fprintf(stderr, "SANDBOX MODULE DENY mod=[%s] from=[%s]\n",
                    mod.c_str(), filename.c_str());
        }
        return false;
    }

    bool canModuleBeUnsafe ( const std::string &, const std::string &filename ) const override {
        return is_trusted_callback_context(filename);
    }

    bool isWithModuleUnsafe ( const std::string &, const std::string & ) const override {
        return false;
    }

    bool isOptionAllowed ( const std::string &opt,
                           const std::string &from ) const override {
        bool trusted = is_trusted_callback_context(from);
        if (trace_) {
            fprintf(stderr, "SANDBOX OPTION opt=[%s] from=[%s] trusted=%d\n",
                    opt.c_str(), from.c_str(), int(trusted));
        }
        if (trusted) return true;
        return opt == "gen2" || opt == "indenting"
            || opt == "no_unused_function_arguments"
            || opt == "no_unused_block_arguments";
    }

    bool isAnnotationAllowed ( const std::string &ann,
                               const std::string &from ) const override {
        bool trusted = is_trusted_callback_context(from);
        if (trace_) {
            fprintf(stderr, "SANDBOX ANNOTATION ann=[%s] from=[%s] trusted=%d\n",
                    ann.c_str(), from.c_str(), int(trusted));
        }
        if (trusted) return true;
        return ann == "export" || ann == "private";
    }
};

// Names that must never be used by a model-written helper module.  A
// same-named file is not sufficient: the compiler may resolve the require
// to the native/builtin module instead of the model's source file.  The
// list is derived from the runtime plus the staged SDK's module
// declarations/requires/descriptor registrations, so it stays correct
// when the SDK changes.
static std::string trim_ascii ( const std::string &text ) {
    size_t b = 0, e = text.size();
    while (b < e && std::isspace(static_cast<unsigned char>(text[b]))) ++b;
    while (e > b && std::isspace(static_cast<unsigned char>(text[e - 1]))) --e;
    return text.substr(b, e - b);
}

static void collect_reserved_module_names ( const std::string &dasroot,
                                            std::set<std::string> &names ) {
    std::error_code ec;
    std::vector<std::string> roots = {
        dasroot + "/daslib", dasroot + "/modules"
    };
    for (const auto &root : roots) {
        if (!std::filesystem::is_directory(root, ec)) continue;
        for (const auto &entry : std::filesystem::recursive_directory_iterator(root, ec)) {
            if (ec) break;
            if (!entry.is_regular_file(ec)) continue;
            std::string path = entry.path().string();
            std::string filename = entry.path().filename().string();
            bool das = filename.size() > 4
                && filename.compare(filename.size() - 4, 4, ".das") == 0;
            if (!das && filename != ".das_module") continue;
            FILE *f = fopen(path.c_str(), "rb");
            if (!f) continue;
            char line[4096];
            while (fgets(line, sizeof(line), f)) {
                std::string text(line);
                std::string t = trim_ascii(text);
                // module <name> ...
                if (t.compare(0, 7, "module ") == 0) {
                    size_t i = 7;
                    while (i < t.size() && std::isspace(static_cast<unsigned char>(t[i]))) ++i;
                    size_t j = i;
                    while (j < t.size()
                           && (std::isalnum(static_cast<unsigned char>(t[j]))
                               || t[j] == '_')) ++j;
                    if (j > i) names.insert(t.substr(i, j - i));
                }
                // require <name-or-path> [public]
                if (t.compare(0, 8, "require ") == 0) {
                    size_t i = 8;
                    while (i < t.size() && std::isspace(static_cast<unsigned char>(t[i]))) ++i;
                    if (i < t.size() && t[i] == '?') continue;
                    size_t j = i;
                    while (j < t.size()
                           && !std::isspace(static_cast<unsigned char>(t[j]))
                           && t[j] != ';') ++j;
                    std::string req = t.substr(i, j - i);
                    size_t slash = req.find_last_of("/\\");
                    if (slash != std::string::npos) req = req.substr(slash + 1);
                    if (req.size() > 4
                        && req.compare(req.size() - 4, 4, ".das") == 0) {
                        req.resize(req.size() - 4);
                    }
                    if (!req.empty()) names.insert(req);
                }
                // register_native_path("module-name", ...)
                size_t rp = t.find("register_native_path(\"");
                if (rp != std::string::npos) {
                    size_t i = rp + 22;
                    size_t j = i;
                    while (j < t.size() && t[j] != '"') ++j;
                    if (j > i) names.insert(t.substr(i, j - i));
                }
            }
            fclose(f);
        }
    }
}

static std::string module_allowlist_for ( HostProfile profile ) {
    switch (profile) {
        case HostProfile::TrustedEngine:
            return "dasAudio;dasGlfw;dasGlsl;dasOpenGL;dasStbImage";
        case HostProfile::TrustedChat:
            return "dasAudio;dasGlfw;dasGlsl;dasOpenGL;dasStbImage;dasHV;dasOPENAI";
        case HostProfile::SandboxEngine:
            return "dasGlsl;dasOpenGL;dasStbImage";
        case HostProfile::SandboxRun:
        case HostProfile::SandboxMove:
            return "";
        case HostProfile::Auto:
            break;
    }
    return "";
}

// Enumerate native module directories and disable everything outside the
// profile allowlist.  This is an allowlist, not a denylist: unknown future
// SDK modules are disabled too, and a stale SDK cannot add capability.
static void apply_module_allowlist ( const std::string &dasroot,
                                     HostProfile profile,
                                     std::vector<std::string> &disabled ) {
    std::set<std::string> allowed;
    std::string list = module_allowlist_for(profile);
    size_t i = 0;
    while (i <= list.size()) {
        size_t j = list.find(';', i);
        if (j == std::string::npos) j = list.size();
        if (j > i) allowed.insert(list.substr(i, j - i));
        if (j == list.size()) break;
        i = j + 1;
    }
    allowed.erase("dasImgui");
    std::error_code ec;
    std::filesystem::path root = std::filesystem::path(dasroot) / "modules";
    if (std::filesystem::is_directory(root, ec)) {
        for (const auto &entry : std::filesystem::directory_iterator(root, ec)) {
            if (ec) break;
            if (!entry.is_directory(ec)) continue;
            std::string name = entry.path().filename().string();
            if (!allowed.count(name)) disabled.push_back(name);
        }
    }
    if (std::find(disabled.begin(), disabled.end(), "dasImgui") == disabled.end()) {
        disabled.push_back("dasImgui");
    }
}

static HostProfile auto_profile_for ( const std::string &workspace,
                                      const std::string &script ) {
    std::string rel = path_relative_to(workspace, script);
    if (rel.empty()) return HostProfile::SandboxRun;
    if (rel == "engine/app.das" || rel == "maze/app.das") {
        return HostProfile::TrustedEngine;
    }
    if (rel == "chat/app.das" || rel == "chat/bench_turn.das"
        || rel == "chat/tests/run_chat_tests.das") {
        return HostProfile::TrustedChat;
    }
    if (rel_has_prefix(rel, "games") || rel_has_prefix(rel, "game")
        || rel_has_prefix(rel, "maze") || rel_has_prefix(rel, "engine")) {
        return HostProfile::SandboxEngine;
    }
    return HostProfile::SandboxRun;
}

static bool profile_is_trusted ( HostProfile p ) {
    return p == HostProfile::TrustedEngine || p == HostProfile::TrustedChat;
}

// A trusted profile is a property of a small set of immutable entry points,
// never a command-line capability.  This matters for the assistant as well
// as for the chat model: neither may turn an arbitrary script (including a
// scripts/ or games/ file, a temporary file, or a newly added file under
// chat/) into trusted code by passing -trusted-engine/-trusted-chat.
static bool trusted_profile_allowed ( HostProfile profile,
                                      const std::string &workspace,
                                      const std::string &script ) {
    std::string rel = path_relative_to(workspace, script);
    if (rel.empty()) return false;
    if (profile == HostProfile::TrustedEngine) {
        return rel == "engine/app.das" || rel == "maze/app.das";
    }
    if (profile == HostProfile::TrustedChat) {
        return rel == "chat/app.das" || rel == "chat/bench_turn.das"
            || rel == "chat/tests/run_chat_tests.das"
            || rel == "chat/tests/fixture_ok.das"
            || rel == "chat/tests/symlink_probe.das";
    }
    return false;
}

static int run_game ( const std::string &dasroot, const std::string &workspace,
                      const std::string &script, HostProfile profile,
                      bool jit, bool compile_only,
                      const std::vector<std::string> &tail ) {
    using namespace das;
    // the daslang CLI registration order: builtins, Initialize
    register_builtin_modules();
    setDasRoot(dasroot);
    if (module_allowlist_for(profile).find("dasGlfw") != std::string::npos) {
        preload_bundled_glfw(dasroot);
    }

    TextWriter tout;
    // Dynamic-module descriptors are trusted runtime metadata.  Load them
    // with normal file access; the sandbox policy applies to the entry
    // script and every module it reaches, not to descriptor bookkeeping.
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
        // Allowlist: every module directory not needed by this profile is
        // disabled before its descriptor runs.  The whole project is
        // ImGui-free, and a stale SDK cannot add capability to a sandbox.
        apply_module_allowlist(dasroot, profile, disabledModules);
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
    // Snapshot the native module names before compiling untrusted code.
    // The resolver may prefer a builtin/native module over a model file
    // with the same name, so such names are never valid helper modules.
    std::set<std::string> nativeModules;
    bool traceModules = getenv("ONETRI_SANDBOX_TRACE") != nullptr;
    Module::foreach([&] ( Module *m ) {
        nativeModules.insert(m->name);
        if (traceModules) {
            fprintf(stderr, "SANDBOX MODULE LIST name=[%s] file=[%s] builtIn=%d\n",
                    m->name.c_str(), m->fileName.c_str(), int(m->builtIn));
        }
        return true;
    });
    collect_reserved_module_names(dasroot, nativeModules);

    if (profile_is_sandbox(profile)) {
        access = make_smart<SandboxFileAccess>(workspace, dasroot, script,
                                               profile, nativeModules);
    }
    ModuleFileCache moduleCache;
    ModuleGroup dummyGroup;
    CodeOfPolicies policies;
    if (profile_is_sandbox(profile)) {
        if (jit) {
            fprintf(stderr, "HOST ERROR: JIT is not available in the sandbox\n");
            return 1;
        }
        policies.persistent_heap = false;
        policies.stack = 256 * 1024;
        policies.max_heap_allocated = 64ull << 20;
        policies.max_string_heap_allocated = 16ull << 20;
    } else {
        policies.persistent_heap = true;
    }
    // The module cache is an optimization for trusted profiles only.
    // Untrusted code must be parsed and policy-checked on every run; a
    // cached AST must never become a way around the sandbox.
    bool use_module_cache = !profile_is_sandbox(profile);
    if (use_module_cache) {
        moduleCache.install(ModuleFileCache::defaultPath(script, "", ""),
                            ModuleFileCache::defaultPath(script, "", ""), false);
    }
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
    if (compile_only) return 0;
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

static void print_usage ( const char *prog ) {
    if (!prog || !*prog) prog = "onetri";
    std::printf(
        "OneTri engine host - sandboxed daslang runtime\n"
        "\n"
        "Usage:\n"
        "  %s [options] [-- script-args...]\n"
        "  %s -script PATH [options] [-- script-args...]\n"
        "  daslang script.das [script-args...]   (compatibility alias)\n"
        "\n"
        "Options:\n"
        "  -h, --help          Show this help and exit.\n"
        "  -script PATH        Entry script (default: engine/app.das).\n"
        "  -dasroot PATH       Accepted only for the host's own runtime root.\n"
        "  -workspace PATH     Accepted only for the protected project root.\n"
        "  -jit                Run through LLVM JIT (trusted profiles only).\n"
        "  -compile-only       Compile the entry script without running main().\n"
        "  -sandbox-run        Force the strict run sandbox.\n"
        "  -sandbox-move       Force the move sandbox.\n"
        "  -sandbox-engine     Force the headless one-triangle engine sandbox.\n"
        "  -trusted-engine     Allow only protected engine/maze entry points.\n"
        "  -trusted-chat       Allow only protected chat entry points.\n"
        "  --                  Pass all following arguments to the script.\n"
        "\n"
        "The daslang compatibility alias also accepts -version/--version.\n",
        prog, prog);
}

} // namespace onetri_host

int main ( int argc, char **argv ) {
    std::string script = "engine/app.das";
    std::string dasroot;
    std::string workspace;
    onetri_host::HostProfile profile = onetri_host::HostProfile::Auto;
    bool jit = false;
    bool compile_only = false;
    bool workspace_explicit = false;
    bool script_explicit = false;
    std::vector<std::string> tail;
    bool after_dd = false;
    // The package's bin/daslang is a compatibility alias for this host, so
    // the assistant cannot bypass the sandbox with the stock SDK launcher.
    // It accepts the stock "daslang script.das [args]" spelling in addition
    // to the host's -script form.
    std::string argv0 = argc > 0 && argv[0] ? std::string(argv[0]) : std::string();
    size_t argv0_slash = argv0.find_last_of("/\\");
    std::string argv0_base = argv0_slash == std::string::npos
        ? argv0 : argv0.substr(argv0_slash + 1);
    for (auto &c : argv0_base) c = char(std::tolower(static_cast<unsigned char>(c)));
    bool daslang_compat = argv0_base.rfind("daslang", 0) == 0;
    if (daslang_compat && argc == 2 && (std::string(argv[1]) == "-version"
        || std::string(argv[1]) == "--version")) {
        printf("onetri host (sandboxed daslang-compatible launcher)\n");
        return 0;
    }
    for (int i = 1; i < argc; ++i) {
        std::string a = argv[i];
        if (!after_dd && a == "--") { after_dd = true; continue; }
        if (!after_dd && (a == "-h" || a == "--help" || a == "-help")) {
            onetri_host::print_usage(argv0_base.c_str());
            return 0;
        }
        if (!after_dd && a == "-script") {
            if (i + 1 >= argc) { fprintf(stderr, "HOST ERROR: -script needs a value\n"); return 2; }
            script = argv[++i];
            script_explicit = true;
            continue;
        }
        if (!after_dd && a == "-dasroot") {
            if (i + 1 >= argc) { fprintf(stderr, "HOST ERROR: -dasroot needs a value\n"); return 2; }
            dasroot = argv[++i];
            continue;
        }
        if (!after_dd && a == "-jit") { jit = true; continue; }
        if (!after_dd && a == "-compile-only") { compile_only = true; continue; }
        if (!after_dd && a == "-workspace") {
            if (i + 1 >= argc) { fprintf(stderr, "HOST ERROR: -workspace needs a value\n"); return 2; }
            workspace = argv[++i];
            workspace_explicit = true;
            continue;
        }
        if (!after_dd && a == "-sandbox-run") {
            profile = onetri_host::HostProfile::SandboxRun; continue;
        }
        if (!after_dd && a == "-sandbox-move") {
            profile = onetri_host::HostProfile::SandboxMove; continue;
        }
        if (!after_dd && a == "-sandbox-engine") {
            profile = onetri_host::HostProfile::SandboxEngine; continue;
        }
        if (!after_dd && a == "-trusted-engine") {
            profile = onetri_host::HostProfile::TrustedEngine; continue;
        }
        if (!after_dd && a == "-trusted-chat") {
            profile = onetri_host::HostProfile::TrustedChat; continue;
        }
        if (!after_dd && daslang_compat && !script_explicit
            && a.size() > 4 && a[0] != '-'
            && a.compare(a.size() - 4, 4, ".das") == 0) {
            script = a;
            script_explicit = true;
            continue;
        }
        tail.push_back(a);
    }
    // Security roots are derived from the executable, not from the caller.
    // A caller-selected -dasroot/-workspace must never turn an
    // attacker-created directory into a source of trusted runtime modules or
    // protected engine/chat entry points.  This binds the assistant to the
    // same boundary as the chat model.
    //
    // Package layout: <root>/bin/onetri with <root>/engine and <root>/daslib.
    // SDK development layout: <project>/sdk/bin/onetri, where the protected
    // project sources live in <project> and runtime libraries in sdk/.
    std::string runtime_root = onetri_host::canonical_path(
        onetri_host::exe_dir() + "/..");
    std::string project_root = runtime_root;
    if (!onetri_host::regular_file_exists(runtime_root + "/engine/api.das")) {
        std::string parent = onetri_host::canonical_path(runtime_root + "/..");
        if (onetri_host::regular_file_exists(parent + "/engine/api.das")
            && onetri_host::regular_file_exists(parent + "/chat/app.das")
            && onetri_host::file_exists(runtime_root + "/daslib")) {
            project_root = parent;
        }
    }
    if (!dasroot.empty()
        && onetri_host::canonical_path(dasroot) != runtime_root) {
        fprintf(stderr,
                "HOST SECURITY: -dasroot is fixed to the host runtime root %s; "
                "refusing caller-selected runtime root %s\n",
                runtime_root.c_str(), dasroot.c_str());
        return 2;
    }
    if (workspace_explicit
        && onetri_host::canonical_path(workspace) != project_root) {
        fprintf(stderr,
                "HOST SECURITY: -workspace is fixed to the protected project "
                "root %s; refusing caller-selected workspace %s\n",
                project_root.c_str(), workspace.c_str());
        return 2;
    }
    dasroot = runtime_root;
    workspace = project_root;
    bool run_from_project = false;
    script = onetri_host::resolve_script_path(dasroot, script, run_from_project);
    // A direct bin/onetri call from another directory should behave like the
    // launcher: the runtime root supplies scripts and their data (sounds,
    // models, chat state).  An existing caller-relative script keeps the
    // caller's working directory.
    if (onetri_host::path_is_within(script, project_root)) run_from_project = true;
    if (run_from_project) script = onetri_host::absolute_path(script);
    if (run_from_project && onetri_chdir(project_root.c_str()) != 0) {
        fprintf(stderr, "HOST ERROR: cannot chdir to the project root %s\n",
                project_root.c_str());
        return 1;
    }
    if (profile == onetri_host::HostProfile::Auto) {
        profile = onetri_host::auto_profile_for(workspace, script);
    } else if (onetri_host::profile_is_trusted(profile)
               && !onetri_host::trusted_profile_allowed(profile, workspace, script)) {
        // Fail closed: a trusted flag cannot elevate an arbitrary script.
        // Re-derive the least-privilege profile from the actual path.
        onetri_host::HostProfile downgraded =
            onetri_host::auto_profile_for(workspace, script);
        fprintf(stderr,
                "HOST SECURITY: trusted profile requires a protected entry point; "
                "running %s in the sandbox profile\n", script.c_str());
        profile = downgraded;
    }
    int rc = onetri_host::run_game(dasroot, workspace, script, profile,
                                   jit, compile_only, tail);
    das::Module::Shutdown(true, true);
    return rc;
}
