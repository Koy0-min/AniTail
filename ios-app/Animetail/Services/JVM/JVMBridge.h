#ifndef ANITAIL_JVM_BRIDGE_H
#define ANITAIL_JVM_BRIDGE_H

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Returns true if an embedded OpenJDK runtime (`JNI_CreateJavaVM`) is linked statically
/// or present as `libjvm.dylib` inside `java_home`.
bool anitail_jvm_is_available(void);
bool anitail_jvm_is_available_at(const char *java_home);

/// Starts the embedded OpenJDK VM in interpreter mode (`-Xint`, no JIT required).
/// Returns 0 on success, or a non-zero error code. Writes a human-readable error into `err_buf` on failure.
int anitail_jvm_start(
    const char *java_home,
    const char *host_jar_path,
    const char *data_dir,
    char *err_buf,
    int err_buf_len
);

/// Invokes `app.anitail.host.AniTailExtensionHost.dispatch(String)` and returns a newly allocated UTF-8 JSON string.
/// Caller must free the returned pointer with `anitail_jvm_free_string`.
char *anitail_jvm_dispatch(const char *request_json);

/// Frees a string returned by `anitail_jvm_dispatch`.
void anitail_jvm_free_string(char *ptr);

#ifdef __cplusplus
}
#endif

#endif /* ANITAIL_JVM_BRIDGE_H */
