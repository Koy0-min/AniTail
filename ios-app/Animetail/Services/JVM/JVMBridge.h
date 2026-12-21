#ifndef ANITAIL_JVM_BRIDGE_H
#define ANITAIL_JVM_BRIDGE_H

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Redirects process stdout and stderr (unbuffered) to `log_file_path` (e.g. Documents/jvm.log)
/// so OpenJDK output and JNI ExceptionDescribe stack traces are captured on disk.
/// Returns 0 on success, -1 on failure.
int anitail_jvm_redirect_stdio(const char *log_file_path);

/// Installs async-signal-safe POSIX fatal signal handlers (SIGABRT, SIGSEGV, SIGBUS, SIGILL,
/// SIGTRAP, SIGFPE) that write the signal number and native backtrace to `crash_log_path`.
void anitail_install_crash_signal_handler(const char *crash_log_path);

/// Returns true if an embedded OpenJDK runtime (`JNI_CreateJavaVM`) is linked statically
/// or present as `libjvm.dylib` inside `java_home`.
bool anitail_jvm_is_available(void);
bool anitail_jvm_is_available_at(const char *java_home);

/// Starts the embedded OpenJDK VM on a dedicated 24 MB stack pthread in `-Xint` mode.
/// Returns 0 on success, or a non-zero error code. Writes a human-readable error into `err_buf` on failure.
int anitail_jvm_start(
    const char *java_home,
    const char *host_jar_path,
    const char *data_dir,
    char *err_buf,
    int err_buf_len
);

/// Boot self-test Step (a): calls `java.lang.System.getProperty("java.version")` on the dedicated JVM thread.
/// Returns 0 on success and writes the version string into `out_buf`.
int anitail_jvm_get_java_version(
    char *out_buf,
    int out_buf_len,
    char *err_buf,
    int err_buf_len
);

/// Boot self-test Step (b): loads `app/anitail/host/AniTailExtensionHost` from `anitail-extension-host.jar`
/// and invokes `selfTestPing()` (returns `"ok"`).
/// Returns 0 on success and writes the result into `out_buf`.
int anitail_jvm_selftest_host_ping(
    char *out_buf,
    int out_buf_len,
    char *err_buf,
    int err_buf_len
);

/// Invokes `app.anitail.host.AniTailExtensionHost.dispatch(String)` on the dedicated JVM thread
/// and returns a newly allocated UTF-8 JSON string.
/// Caller must free the returned pointer with `anitail_jvm_free_string`.
char *anitail_jvm_dispatch(const char *request_json);

/// Frees a string returned by `anitail_jvm_dispatch`.
void anitail_jvm_free_string(char *ptr);

/// Callback invoked by the JVM (`app.anitail.host.CloudflareBridge.nativeSolveChallenge`)
/// on a background JVM/OkHttp thread when a 403/503 Cloudflare challenge is encountered.
/// Must return a newly heap-allocated UTF-8 JSON string (`strdup`/`malloc`) or NULL;
/// the C bridge frees the returned pointer after copying it into a Java String.
typedef char *(*anitail_cf_solver_fn)(const char *url, const char *user_agent);

/// Registers the Swift Cloudflare WKWebView solver callback.
void anitail_jvm_set_cloudflare_solver(anitail_cf_solver_fn solver);

#ifdef __cplusplus
}
#endif

#endif /* ANITAIL_JVM_BRIDGE_H */
