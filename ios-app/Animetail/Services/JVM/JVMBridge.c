#include "JVMBridge.h"

#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <execinfo.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

/*
 * Minimal JNI ABI definitions (matches standard OpenJDK jni.h for 64-bit arm64/x86_64)
 * so this C bridge compiles cleanly without requiring JDK headers at compile time.
 */
typedef int32_t jint;
typedef int64_t jlong;
typedef uint8_t jboolean;
typedef void *jobject;
typedef jobject jclass;
typedef jobject jstring;
typedef void *jmethodID;
typedef union jvalue {
    jboolean z;
    jint i;
    jlong j;
    jobject l;
} jvalue;

#define JNI_OK 0
#define JNI_VERSION_1_8 0x00010008

typedef struct JavaVMOption {
    char *optionString;
    void *extraInfo;
} JavaVMOption;

typedef struct JavaVMInitArgs {
    jint version;
    jint nOptions;
    JavaVMOption *options;
    jboolean ignoreUnrecognized;
} JavaVMInitArgs;

struct JNINativeInterface_;
typedef const struct JNINativeInterface_ *JNIEnv;

struct JNIInvokeInterface_;
typedef const struct JNIInvokeInterface_ *JavaVM;

struct JNIInvokeInterface_ {
    void *reserved0;
    void *reserved1;
    void *reserved2;
    jint (*DestroyJavaVM)(JavaVM *vm);
    jint (*AttachCurrentThread)(JavaVM *vm, void **penv, void *args);
    jint (*DetachCurrentThread)(JavaVM *vm);
    jint (*GetEnv)(JavaVM *vm, void **penv, jint version);
    jint (*AttachCurrentThreadAsDaemon)(JavaVM *vm, void **penv, void *args);
};

/*
 * Offset-accurate JNIEnv function table (OpenJDK JNI spec):
 *   6: FindClass
 *  15: ExceptionOccurred
 *  16: ExceptionDescribe
 *  17: ExceptionClear
 *  21: NewGlobalRef
 *  23: DeleteLocalRef
 * 113: GetStaticMethodID
 * 116: CallStaticObjectMethodA
 * 167: NewStringUTF
 * 169: GetStringUTFChars
 * 170: ReleaseStringUTFChars
 * 215: RegisterNatives
 * 228: ExceptionCheck
 */
struct JNINativeInterface_ {
    void *slots[232];
};

typedef struct JNINativeMethod {
    const char *name;
    const char *signature;
    void *fnPtr;
} JNINativeMethod;

typedef jclass (*FnFindClass)(JNIEnv *env, const char *name);
typedef jobject (*FnExceptionOccurred)(JNIEnv *env);
typedef void (*FnExceptionDescribe)(JNIEnv *env);
typedef void (*FnExceptionClear)(JNIEnv *env);
typedef jboolean (*FnExceptionCheck)(JNIEnv *env);
typedef jobject (*FnNewGlobalRef)(JNIEnv *env, jobject lobj);
typedef void (*FnDeleteLocalRef)(JNIEnv *env, jobject obj);
typedef jmethodID (*FnGetStaticMethodID)(JNIEnv *env, jclass clazz, const char *name, const char *sig);
typedef jobject (*FnCallStaticObjectMethodA)(JNIEnv *env, jclass clazz, jmethodID methodID, const jvalue *args);
typedef jstring (*FnNewStringUTF)(JNIEnv *env, const char *utf);
typedef const char *(*FnGetStringUTFChars)(JNIEnv *env, jstring str, jboolean *isCopy);
typedef void (*FnReleaseStringUTFChars)(JNIEnv *env, jstring str, const char *chars);
typedef jint (*FnRegisterNatives)(JNIEnv *env, jclass clazz, const JNINativeMethod *methods, jint nMethods);

static anitail_cf_solver_fn g_cf_solver = NULL;

void anitail_jvm_set_cloudflare_solver(anitail_cf_solver_fn solver) {
    g_cf_solver = solver;
}

static jstring jni_cf_solve_challenge(JNIEnv *env, jclass clazz, jstring j_url, jstring j_ua) {
    (void)clazz;
    anitail_cf_solver_fn solver = g_cf_solver;
    if (!solver || !j_url) {
        return NULL;
    }
    FnNewStringUTF newStringUTF = (FnNewStringUTF)(*env)->slots[167];
    FnGetStringUTFChars getStringUTFChars = (FnGetStringUTFChars)(*env)->slots[169];
    FnReleaseStringUTFChars releaseStringUTFChars = (FnReleaseStringUTFChars)(*env)->slots[170];

    const char *url_utf = getStringUTFChars(env, j_url, NULL);
    const char *ua_utf = j_ua ? getStringUTFChars(env, j_ua, NULL) : NULL;
    char *result_json = solver(url_utf ? url_utf : "", ua_utf ? ua_utf : "");

    if (url_utf) releaseStringUTFChars(env, j_url, url_utf);
    if (j_ua && ua_utf) releaseStringUTFChars(env, j_ua, ua_utf);

    if (!result_json) {
        return NULL;
    }
    jstring out = newStringUTF(env, result_json);
    free(result_json);
    return out;
}

typedef jint (*FnJNI_CreateJavaVM)(JavaVM **pvm, void **penv, void *args);

/* Dedicated 24 MB stack for the single JVM worker pthread (prevents Zero interpreter stack overflow). */
static const size_t kJvmWorkerStackSize = 24 * 1024 * 1024;

static void *g_libjvm_handle = NULL;
static JavaVM *g_vm = NULL;
static JNIEnv *g_worker_env = NULL;
static jclass g_host_class = NULL;
static jmethodID g_dispatch_method = NULL;
static char g_jvm_log_dir[1024] = {0};

static const char *kLibJvmRelPaths[] = {
    "lib/server/libjvm.dylib",
    "lib/zero/libjvm.dylib",
    "lib/client/libjvm.dylib",
    "lib/libjvm.dylib",
    "jre/lib/server/libjvm.dylib",
    "jre/lib/zero/libjvm.dylib",
    NULL
};

static const char *kLibJliRelPaths[] = {
    "lib/libjli.dylib",
    "lib/jli/libjli.dylib",
    "jre/lib/jli/libjli.dylib",
    NULL
};

static void jvm_log_line(const char *msg) {
    time_t now = time(NULL);
    struct tm tm_now;
    localtime_r(&now, &tm_now);
    char ts[32];
    strftime(ts, sizeof(ts), "%H:%M:%S", &tm_now);
    fprintf(stderr, "[%s] [JVMBridge] %s\n", ts, msg);
    fflush(stderr);
}

static void write_err(char *buf, int len, const char *msg) {
    if (buf && len > 0) {
        snprintf(buf, (size_t)len, "%s", msg ? msg : "unknown error");
    }
}

/*
 * Runs ExceptionCheck -> ExceptionDescribe -> ExceptionClear after every JNI call.
 * Returns true if an exception was pending (and cleared), false otherwise.
 */
static bool check_and_clear_jni_exception(JNIEnv *env, const char *context, char *err_buf, int err_buf_len) {
    if (!env) return false;
    FnExceptionCheck exceptionCheck = (FnExceptionCheck)(*env)->slots[228];
    FnExceptionDescribe exceptionDescribe = (FnExceptionDescribe)(*env)->slots[16];
    FnExceptionClear exceptionClear = (FnExceptionClear)(*env)->slots[17];

    if (exceptionCheck && exceptionCheck(env)) {
        fprintf(stderr, "[JVMBridge] JNI exception pending after %s:\n", context);
        fflush(stderr);
        if (exceptionDescribe) {
            exceptionDescribe(env);
            fflush(stderr);
        }
        if (exceptionClear) {
            exceptionClear(env);
        }
        if (err_buf && err_buf_len > 0) {
            snprintf(err_buf, (size_t)err_buf_len, "Java exception during %s (see Documents/jvm.log for stack trace).", context);
        }
        return true;
    }
    return false;
}

int anitail_jvm_redirect_stdio(const char *log_file_path) {
    if (!log_file_path || log_file_path[0] == '\0') {
        return -1;
    }

    /* Record parent directory for -XX:ErrorFile */
    snprintf(g_jvm_log_dir, sizeof(g_jvm_log_dir), "%s", log_file_path);
    char *slash = strrchr(g_jvm_log_dir, '/');
    if (slash) {
        *slash = '\0';
    } else {
        g_jvm_log_dir[0] = '\0';
    }

    int fd = open(log_file_path, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd < 0) {
        return -1;
    }

    if (dup2(fd, STDOUT_FILENO) < 0 || dup2(fd, STDERR_FILENO) < 0) {
        close(fd);
        return -1;
    }
    if (fd != STDOUT_FILENO && fd != STDERR_FILENO) {
        close(fd);
    }

    /* Unbuffered so crash output flushes immediately before process exit. */
    setvbuf(stdout, NULL, _IONBF, 0);
    setvbuf(stderr, NULL, _IONBF, 0);

    jvm_log_line("=== stdout/stderr redirected to jvm.log ===");
    return 0;
}

static char g_crash_log_path[1024] = {0};

static void anitail_fatal_signal_handler(int sig) {
    if (g_crash_log_path[0] != '\0') {
        int fd = open(g_crash_log_path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
        if (fd >= 0) {
            const char *hdr = "=== FATAL SIGNAL CAUGHT ===\nSignal: ";
            (void)write(fd, hdr, strlen(hdr));

            char num[16];
            int n = sig;
            int idx = (int)sizeof(num) - 1;
            num[idx--] = '\0';
            if (n == 0) {
                num[idx--] = '0';
            } else {
                while (n > 0 && idx >= 0) {
                    num[idx--] = (char)('0' + (n % 10));
                    n /= 10;
                }
            }
            const char *num_start = &num[idx + 1];
            (void)write(fd, num_start, strlen(num_start));

            const char *sep = "\nBacktrace:\n";
            (void)write(fd, sep, strlen(sep));

            void *frames[64];
            int count = backtrace(frames, 64);
            if (count > 0) {
                backtrace_symbols_fd(frames, count, fd);
            }
            close(fd);
        }
    }
    signal(sig, SIG_DFL);
    raise(sig);
}

void anitail_install_crash_signal_handler(const char *crash_log_path) {
    if (!crash_log_path || crash_log_path[0] == '\0') return;
    snprintf(g_crash_log_path, sizeof(g_crash_log_path), "%s", crash_log_path);

    const int sigs[] = { SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE };
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_handler = anitail_fatal_signal_handler;
    sigemptyset(&sa.sa_mask);
    for (size_t i = 0; i < sizeof(sigs) / sizeof(sigs[0]); i++) {
        sigaction(sigs[i], &sa, NULL);
    }
}

static bool find_libjvm_path(const char *java_home, char *out_path, size_t out_len) {
    if (!java_home || java_home[0] == '\0') return false;
    for (int i = 0; kLibJvmRelPaths[i] != NULL; i++) {
        snprintf(out_path, out_len, "%s/%s", java_home, kLibJvmRelPaths[i]);
        if (access(out_path, R_OK) == 0) {
            return true;
        }
    }
    return false;
}

static FnJNI_CreateJavaVM resolve_create_java_vm(const char *java_home, char *err_buf, int err_buf_len) {
    /* 1) Static link check (OpenJDK static libs linked directly into the binary) */
    FnJNI_CreateJavaVM fn = (FnJNI_CreateJavaVM)dlsym(RTLD_DEFAULT, "JNI_CreateJavaVM");
    if (fn) {
        jvm_log_line("Resolved JNI_CreateJavaVM via RTLD_DEFAULT (statically linked).");
        return fn;
    }

    /* 2) Already dlopen'd handle */
    if (g_libjvm_handle) {
        fn = (FnJNI_CreateJavaVM)dlsym(g_libjvm_handle, "JNI_CreateJavaVM");
        if (fn) return fn;
    }

    /* 3) Dynamic load from bundled java_bundle */
    if (!java_home || java_home[0] == '\0') {
        return NULL;
    }

    char jli_path[1024];
    for (int i = 0; kLibJliRelPaths[i] != NULL; i++) {
        snprintf(jli_path, sizeof(jli_path), "%s/%s", java_home, kLibJliRelPaths[i]);
        if (access(jli_path, R_OK) == 0) {
            dlopen(jli_path, RTLD_GLOBAL | RTLD_LAZY);
            break;
        }
    }

    char jvm_path[1024];
    if (!find_libjvm_path(java_home, jvm_path, sizeof(jvm_path))) {
        if (err_buf && err_buf_len > 0) {
            snprintf(err_buf, (size_t)err_buf_len, "libjvm.dylib not found inside %s", java_home);
        }
        return NULL;
    }

    g_libjvm_handle = dlopen(jvm_path, RTLD_GLOBAL | RTLD_NOW);
    if (!g_libjvm_handle) {
        const char *dlerr = dlerror();
        if (err_buf && err_buf_len > 0) {
            snprintf(err_buf, (size_t)err_buf_len, "dlopen(%s) failed: %s", jvm_path, dlerr ? dlerr : "unknown error");
        }
        return NULL;
    }

    fn = (FnJNI_CreateJavaVM)dlsym(g_libjvm_handle, "JNI_CreateJavaVM");
    if (!fn && err_buf && err_buf_len > 0) {
        snprintf(err_buf, (size_t)err_buf_len, "JNI_CreateJavaVM symbol not found in %s", jvm_path);
    }
    return fn;
}

bool anitail_jvm_is_available(void) {
    return dlsym(RTLD_DEFAULT, "JNI_CreateJavaVM") != NULL || g_libjvm_handle != NULL;
}

bool anitail_jvm_is_available_at(const char *java_home) {
    if (anitail_jvm_is_available()) return true;
    char jvm_path[1024];
    return find_libjvm_path(java_home, jvm_path, sizeof(jvm_path));
}

static char *dup_error_json(const char *msg) {
    size_t len = (msg ? strlen(msg) : 0) + 64;
    char *out = (char *)malloc(len);
    if (!out) return NULL;
    snprintf(out, len, "{\"ok\":false,\"error\":\"%s\"}", msg ? msg : "unknown error");
    return out;
}

/* ============================================================================
 * Dedicated Big-Stack JVM Worker Thread (24 MB stack)
 * Every JNI_CreateJavaVM and JNI call runs exclusively on this single pthread.
 * ============================================================================ */

typedef enum {
    JVM_CMD_NONE = 0,
    JVM_CMD_START,
    JVM_CMD_GET_JAVA_VERSION,
    JVM_CMD_SELFTEST_HOST_PING,
    JVM_CMD_DISPATCH
} JvmCommandKind;

typedef struct {
    JvmCommandKind kind;
    /* Inputs */
    const char *java_home;
    const char *host_jar_path;
    const char *data_dir;
    const char *request_json;
    /* Outputs */
    int rc;
    char *out_buf;
    int out_buf_len;
    char *err_buf;
    int err_buf_len;
    char *dispatch_result;
    /* Sync */
    bool done;
} JvmWorkerJob;

static pthread_mutex_t g_call_mutex = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t g_worker_mutex = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t g_worker_cond = PTHREAD_COND_INITIALIZER;
static pthread_cond_t g_done_cond = PTHREAD_COND_INITIALIZER;
static pthread_t g_worker_thread;
static bool g_worker_started = false;
static JvmWorkerJob *g_pending_job = NULL;

static void log_directory_listing(const char *label, const char *dir_path) {
    DIR *dir = opendir(dir_path);
    if (!dir) {
        fprintf(stderr, "[JVMBridge]   ls %s (%s): FAILED (errno=%d: %s)\n",
                label, dir_path, errno, strerror(errno));
        fflush(stderr);
        return;
    }
    fprintf(stderr, "[JVMBridge]   ls %s (%s):\n", label, dir_path);
    struct dirent *ent;
    int count = 0;
    while ((ent = readdir(dir)) != NULL) {
        if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0) {
            continue;
        }
        char full[1280];
        snprintf(full, sizeof(full), "%s/%s", dir_path, ent->d_name);
        struct stat est;
        if (stat(full, &est) == 0) {
            if (S_ISDIR(est.st_mode)) {
                fprintf(stderr, "[JVMBridge]     %s/\n", ent->d_name);
            } else {
                fprintf(stderr, "[JVMBridge]     %s (%lld bytes)\n", ent->d_name, (long long)est.st_size);
            }
        } else {
            fprintf(stderr, "[JVMBridge]     %s\n", ent->d_name);
        }
        count++;
    }
    if (count == 0) {
        fprintf(stderr, "[JVMBridge]     (empty)\n");
    }
    closedir(dir);
    fflush(stderr);
}

static int worker_do_start(
    const char *java_home,
    const char *host_jar_path,
    const char *data_dir,
    char *err_buf,
    int err_buf_len
) {
    if (g_vm != NULL && g_worker_env != NULL) {
        jvm_log_line("JVM already started on worker thread.");
        return 0;
    }

    fprintf(stderr, "[JVMBridge] worker_do_start()\n");
    fprintf(stderr, "[JVMBridge]   java_home     = %s\n", java_home ? java_home : "(null)");
    fprintf(stderr, "[JVMBridge]   host_jar_path = %s\n", host_jar_path ? host_jar_path : "(null)");
    fprintf(stderr, "[JVMBridge]   data_dir      = %s\n", data_dir ? data_dir : "(null)");
    fflush(stderr);

    if (!java_home || java_home[0] == '\0') {
        write_err(err_buf, err_buf_len, "java_home is empty.");
        jvm_log_line("ERROR: java_home is empty.");
        return -10;
    }

    /* Verify java_home/lib/modules exists before starting the VM */
    char modules_path[1024];
    snprintf(modules_path, sizeof(modules_path), "%s/lib/modules", java_home);
    struct stat st;
    if (stat(modules_path, &st) != 0) {
        char msg[1200];
        snprintf(msg, sizeof(msg), "Missing jimage at %s (errno=%d: %s)", modules_path, errno, strerror(errno));
        jvm_log_line(msg);
        write_err(err_buf, err_buf_len, msg);
        return -11;
    }
    fprintf(stderr, "[JVMBridge]   lib/modules   = %s (%lld bytes)\n", modules_path, (long long)st.st_size);
    fflush(stderr);

    char bundle_lib_dir[1024];
    char bundle_conf_dir[1024];
    snprintf(bundle_lib_dir, sizeof(bundle_lib_dir), "%s/lib", java_home);
    snprintf(bundle_conf_dir, sizeof(bundle_conf_dir), "%s/conf", java_home);
    log_directory_listing("java_bundle/lib", bundle_lib_dir);
    log_directory_listing("java_bundle/conf", bundle_conf_dir);

    if (host_jar_path && host_jar_path[0] != '\0') {
        struct stat jst;
        if (stat(host_jar_path, &jst) == 0) {
            fprintf(stderr, "[JVMBridge]   host_jar      = %s (%lld bytes)\n", host_jar_path, (long long)jst.st_size);
        } else {
            fprintf(stderr, "[JVMBridge]   WARNING: host_jar missing at %s (errno=%d)\n", host_jar_path, errno);
        }
        fflush(stderr);
    }

    /* Set JAVA_HOME before JNI_CreateJavaVM so patched os::init_system_properties_values() uses it */
    if (setenv("JAVA_HOME", java_home, 1) != 0) {
        int saved_errno = errno;
        fprintf(stderr, "[JVMBridge] WARNING: setenv(JAVA_HOME) failed (errno=%d: %s)\n",
                saved_errno, strerror(saved_errno));
        fflush(stderr);
    }
    const char *env_java_home = getenv("JAVA_HOME");
    fprintf(stderr, "[JVMBridge]   getenv(JAVA_HOME) = %s\n", env_java_home ? env_java_home : "(null)");
    char env_modules_path[1024];
    snprintf(env_modules_path, sizeof(env_modules_path), "%s/lib/modules", env_java_home ? env_java_home : "");
    int acc_rc = access(env_modules_path, R_OK);
    if (acc_rc == 0) {
        fprintf(stderr, "[JVMBridge]   access(\"%s\", R_OK) = 0 (OK)\n", env_modules_path);
    } else {
        int saved_errno = errno;
        fprintf(stderr, "[JVMBridge]   access(\"%s\", R_OK) = %d (errno=%d: %s)\n",
                env_modules_path, acc_rc, saved_errno, strerror(saved_errno));
    }
    fflush(stderr);

    char dl_err[512] = {0};
    FnJNI_CreateJavaVM create_vm = resolve_create_java_vm(java_home, dl_err, sizeof(dl_err));
    if (!create_vm) {
        const char *m = dl_err[0] ? dl_err : "Embedded OpenJDK runtime is not bundled in this build.";
        jvm_log_line(m);
        write_err(err_buf, err_buf_len, m);
        return -1;
    }

    char opt_home[1024];
    char opt_libpath[1024];
    char opt_bootlibpath[1024];
    char opt_cp[1024];
    char opt_data[1024];
    char opt_tmp[1024];
    char opt_user_home[1024];
    char opt_truststore[1024];
    char opt_errfile[1024];

    snprintf(opt_home, sizeof(opt_home), "-Djava.home=%s", java_home);
    snprintf(opt_libpath, sizeof(opt_libpath), "-Djava.library.path=%s/lib", java_home);
    snprintf(opt_bootlibpath, sizeof(opt_bootlibpath), "-Dsun.boot.library.path=%s/lib", java_home);
    snprintf(opt_cp, sizeof(opt_cp), "-Djava.class.path=%s", host_jar_path ? host_jar_path : "");
    snprintf(opt_data, sizeof(opt_data), "-Danitail.data.dir=%s", data_dir ? data_dir : "");
    snprintf(opt_tmp, sizeof(opt_tmp), "-Djava.io.tmpdir=%s", data_dir ? data_dir : "/tmp");
    snprintf(opt_user_home, sizeof(opt_user_home), "-Duser.home=%s", data_dir ? data_dir : "/tmp");
    snprintf(opt_truststore, sizeof(opt_truststore), "-Djavax.net.ssl.trustStore=%s/lib/security/cacerts", java_home);
    const char *err_dir = (g_jvm_log_dir[0] != '\0') ? g_jvm_log_dir : (data_dir ? data_dir : "/tmp");
    snprintf(opt_errfile, sizeof(opt_errfile), "-XX:ErrorFile=%s/hs_err_pid%%p.log", err_dir);

    JavaVMOption options[] = {
        { "-Xint", NULL },
        { "-Xshare:off", NULL },
        { "-Xverify:none", NULL },
        { "-XX:+UnlockDiagnosticVMOptions", NULL },
        { "-XX:-BytecodeVerificationLocal", NULL },
        { "-XX:-BytecodeVerificationRemote", NULL },
        { "-Xss4m", NULL },
        { "-Xmx256m", NULL },
        { "-Xms32m", NULL },
        { "-XX:+UseSerialGC", NULL },
        { "-XX:-UseCompressedOops", NULL },
        { "-XX:-UsePerfData", NULL },
        { "-XX:+DisableAttachMechanism", NULL },
        { "-Djava.awt.headless=true", NULL },
        { opt_home, NULL },
        { opt_libpath, NULL },
        { opt_bootlibpath, NULL },
        { opt_cp, NULL },
        { opt_data, NULL },
        { opt_tmp, NULL },
        { opt_user_home, NULL },
        { opt_truststore, NULL },
        { "-Djavax.net.ssl.trustStorePassword=changeit", NULL },
        { opt_errfile, NULL },
    };

    JavaVMInitArgs vm_args;
    vm_args.version = JNI_VERSION_1_8;
    vm_args.nOptions = (jint)(sizeof(options) / sizeof(options[0]));
    vm_args.options = options;
    vm_args.ignoreUnrecognized = 1;

    jvm_log_line("Calling JNI_CreateJavaVM on 24 MB stack worker thread...");
    JNIEnv *env = NULL;
    jint rc = create_vm(&g_vm, (void **)&env, &vm_args);
    if (rc != JNI_OK || g_vm == NULL || env == NULL) {
        char msg[160];
        snprintf(msg, sizeof(msg), "JNI_CreateJavaVM failed with code %d", (int)rc);
        jvm_log_line(msg);
        write_err(err_buf, err_buf_len, msg);
        return (int)rc;
    }

    g_worker_env = env;
    jvm_log_line("JNI_CreateJavaVM succeeded!");
    return 0;
}

static int worker_ensure_host_class(char *err_buf, int err_buf_len) {
    if (!g_worker_env) {
        write_err(err_buf, err_buf_len, "JVM is not started.");
        return -1;
    }
    if (g_host_class && g_dispatch_method) {
        return 0;
    }

    JNIEnv *env = g_worker_env;
    FnFindClass findClass = (FnFindClass)(*env)->slots[6];
    FnNewGlobalRef newGlobalRef = (FnNewGlobalRef)(*env)->slots[21];
    FnDeleteLocalRef deleteLocalRef = (FnDeleteLocalRef)(*env)->slots[23];
    FnGetStaticMethodID getStaticMethodID = (FnGetStaticMethodID)(*env)->slots[113];

    jvm_log_line("FindClass(app/anitail/host/AniTailExtensionHost)...");
    jclass local_cls = findClass(env, "app/anitail/host/AniTailExtensionHost");
    if (check_and_clear_jni_exception(env, "FindClass(AniTailExtensionHost)", err_buf, err_buf_len) || !local_cls) {
        if (err_buf && err_buf[0] == '\0') {
            write_err(err_buf, err_buf_len, "Could not find app.anitail.host.AniTailExtensionHost in host JAR.");
        }
        return -2;
    }

    g_host_class = (jclass)newGlobalRef(env, local_cls);
    deleteLocalRef(env, local_cls);
    if (check_and_clear_jni_exception(env, "NewGlobalRef(AniTailExtensionHost)", err_buf, err_buf_len) || !g_host_class) {
        write_err(err_buf, err_buf_len, "NewGlobalRef failed for AniTailExtensionHost.");
        return -2;
    }

    g_dispatch_method = getStaticMethodID(
        env,
        g_host_class,
        "dispatch",
        "(Ljava/lang/String;)Ljava/lang/String;"
    );
    if (check_and_clear_jni_exception(env, "GetStaticMethodID(dispatch)", err_buf, err_buf_len) || !g_dispatch_method) {
        if (err_buf && err_buf[0] == '\0') {
            write_err(err_buf, err_buf_len, "Could not resolve AniTailExtensionHost.dispatch(String).");
        }
        return -3;
    }

    jvm_log_line("Resolved AniTailExtensionHost.dispatch(String) successfully.");

    /* Register CloudflareBridge.nativeSolveChallenge(String, String) -> String (non-fatal if absent) */
    jclass cf_cls = findClass(env, "app/anitail/host/CloudflareBridge");
    if (cf_cls) {
        FnRegisterNatives registerNatives = (FnRegisterNatives)(*env)->slots[215];
        JNINativeMethod cf_method = {
            "nativeSolveChallenge",
            "(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;",
            (void *)jni_cf_solve_challenge
        };
        jint reg_rc = registerNatives(env, cf_cls, &cf_method, 1);
        deleteLocalRef(env, cf_cls);
        if (reg_rc == JNI_OK) {
            jvm_log_line("Registered CloudflareBridge.nativeSolveChallenge native method.");
        } else {
            check_and_clear_jni_exception(env, "RegisterNatives(CloudflareBridge)", NULL, 0);
            jvm_log_line("WARN: RegisterNatives(CloudflareBridge) failed (rc=%d).", reg_rc);
        }
    } else {
        check_and_clear_jni_exception(env, "FindClass(CloudflareBridge)", NULL, 0);
        jvm_log_line("WARN: app/anitail/host/CloudflareBridge not found in host JAR.");
    }

    return 0;
}

static int worker_do_get_java_version(char *out_buf, int out_buf_len, char *err_buf, int err_buf_len) {
    if (!g_worker_env) {
        write_err(err_buf, err_buf_len, "JVM is not started.");
        return -1;
    }

    JNIEnv *env = g_worker_env;
    FnFindClass findClass = (FnFindClass)(*env)->slots[6];
    FnDeleteLocalRef deleteLocalRef = (FnDeleteLocalRef)(*env)->slots[23];
    FnGetStaticMethodID getStaticMethodID = (FnGetStaticMethodID)(*env)->slots[113];
    FnCallStaticObjectMethodA callStaticObjectMethodA = (FnCallStaticObjectMethodA)(*env)->slots[116];
    FnNewStringUTF newStringUTF = (FnNewStringUTF)(*env)->slots[167];
    FnGetStringUTFChars getStringUTFChars = (FnGetStringUTFChars)(*env)->slots[169];
    FnReleaseStringUTFChars releaseStringUTFChars = (FnReleaseStringUTFChars)(*env)->slots[170];

    jvm_log_line("Self-test (a): System.getProperty(\"java.version\")...");
    jclass sysCls = findClass(env, "java/lang/System");
    if (check_and_clear_jni_exception(env, "FindClass(java/lang/System)", err_buf, err_buf_len) || !sysCls) {
        return -1;
    }

    jmethodID getProp = getStaticMethodID(env, sysCls, "getProperty", "(Ljava/lang/String;)Ljava/lang/String;");
    if (check_and_clear_jni_exception(env, "GetStaticMethodID(System.getProperty)", err_buf, err_buf_len) || !getProp) {
        deleteLocalRef(env, sysCls);
        return -2;
    }

    jstring key = newStringUTF(env, "java.version");
    if (check_and_clear_jni_exception(env, "NewStringUTF(java.version)", err_buf, err_buf_len) || !key) {
        deleteLocalRef(env, sysCls);
        return -3;
    }

    jvalue arg;
    arg.l = key;
    jstring val = (jstring)callStaticObjectMethodA(env, sysCls, getProp, &arg);
    deleteLocalRef(env, key);
    deleteLocalRef(env, sysCls);

    if (check_and_clear_jni_exception(env, "CallStaticObjectMethodA(System.getProperty)", err_buf, err_buf_len)) {
        if (val) deleteLocalRef(env, val);
        return -4;
    }

    if (!val) {
        write_err(err_buf, err_buf_len, "System.getProperty(\"java.version\") returned null.");
        return -5;
    }

    const char *utf = getStringUTFChars(env, val, NULL);
    if (check_and_clear_jni_exception(env, "GetStringUTFChars(java.version)", err_buf, err_buf_len) || !utf) {
        deleteLocalRef(env, val);
        return -6;
    }

    fprintf(stderr, "[JVMBridge] Self-test (a) PASS: java.version = %s\n", utf);
    fflush(stderr);
    if (out_buf && out_buf_len > 0) {
        snprintf(out_buf, (size_t)out_buf_len, "%s", utf);
    }
    releaseStringUTFChars(env, val, utf);
    deleteLocalRef(env, val);
    return 0;
}

static int worker_do_selftest_host_ping(char *out_buf, int out_buf_len, char *err_buf, int err_buf_len) {
    if (!g_worker_env) {
        write_err(err_buf, err_buf_len, "JVM is not started.");
        return -1;
    }
    int rc = worker_ensure_host_class(err_buf, err_buf_len);
    if (rc != 0) return rc;

    JNIEnv *env = g_worker_env;
    FnGetStaticMethodID getStaticMethodID = (FnGetStaticMethodID)(*env)->slots[113];
    FnCallStaticObjectMethodA callStaticObjectMethodA = (FnCallStaticObjectMethodA)(*env)->slots[116];
    FnGetStringUTFChars getStringUTFChars = (FnGetStringUTFChars)(*env)->slots[169];
    FnReleaseStringUTFChars releaseStringUTFChars = (FnReleaseStringUTFChars)(*env)->slots[170];
    FnDeleteLocalRef deleteLocalRef = (FnDeleteLocalRef)(*env)->slots[23];

    jvm_log_line("Self-test (b): AniTailExtensionHost.selfTestPing()...");
    jmethodID pingMethod = getStaticMethodID(env, g_host_class, "selfTestPing", "()Ljava/lang/String;");
    if (check_and_clear_jni_exception(env, "GetStaticMethodID(selfTestPing)", err_buf, err_buf_len) || !pingMethod) {
        if (err_buf && err_buf[0] == '\0') {
            write_err(err_buf, err_buf_len, "Could not resolve AniTailExtensionHost.selfTestPing().");
        }
        return -2;
    }

    jstring resp = (jstring)callStaticObjectMethodA(env, g_host_class, pingMethod, NULL);
    if (check_and_clear_jni_exception(env, "CallStaticObjectMethodA(selfTestPing)", err_buf, err_buf_len)) {
        if (resp) deleteLocalRef(env, resp);
        return -3;
    }

    if (!resp) {
        write_err(err_buf, err_buf_len, "selfTestPing() returned null.");
        return -4;
    }

    const char *utf = getStringUTFChars(env, resp, NULL);
    if (check_and_clear_jni_exception(env, "GetStringUTFChars(selfTestPing)", err_buf, err_buf_len) || !utf) {
        deleteLocalRef(env, resp);
        return -5;
    }

    fprintf(stderr, "[JVMBridge] Self-test (b) PASS: selfTestPing() = %s\n", utf);
    fflush(stderr);
    if (out_buf && out_buf_len > 0) {
        snprintf(out_buf, (size_t)out_buf_len, "%s", utf);
    }
    releaseStringUTFChars(env, resp, utf);
    deleteLocalRef(env, resp);
    return 0;
}

static char *worker_do_dispatch(const char *request_json) {
    char err_buf[512] = {0};
    if (!g_worker_env) {
        return dup_error_json("JVM extension host is not started.");
    }
    if (worker_ensure_host_class(err_buf, sizeof(err_buf)) != 0) {
        return dup_error_json(err_buf[0] ? err_buf : "Host class not loaded.");
    }

    JNIEnv *env = g_worker_env;
    FnNewStringUTF newStringUTF = (FnNewStringUTF)(*env)->slots[167];
    FnGetStringUTFChars getStringUTFChars = (FnGetStringUTFChars)(*env)->slots[169];
    FnReleaseStringUTFChars releaseStringUTFChars = (FnReleaseStringUTFChars)(*env)->slots[170];
    FnCallStaticObjectMethodA callStaticObjectMethodA = (FnCallStaticObjectMethodA)(*env)->slots[116];
    FnDeleteLocalRef deleteLocalRef = (FnDeleteLocalRef)(*env)->slots[23];

    jstring jreq = newStringUTF(env, request_json ? request_json : "{}");
    if (check_and_clear_jni_exception(env, "NewStringUTF(request_json)", err_buf, sizeof(err_buf)) || !jreq) {
        return dup_error_json(err_buf[0] ? err_buf : "Failed to allocate Java request string.");
    }

    jvalue arg;
    arg.l = jreq;
    jstring jresp = (jstring)callStaticObjectMethodA(env, g_host_class, g_dispatch_method, &arg);
    deleteLocalRef(env, jreq);

    if (check_and_clear_jni_exception(env, "AniTailExtensionHost.dispatch", err_buf, sizeof(err_buf))) {
        if (jresp) deleteLocalRef(env, jresp);
        return dup_error_json(err_buf[0] ? err_buf : "Unhandled JVM exception during dispatch.");
    }

    char *result = NULL;
    if (jresp != NULL) {
        const char *utf = getStringUTFChars(env, jresp, NULL);
        if (check_and_clear_jni_exception(env, "GetStringUTFChars(dispatch_result)", err_buf, sizeof(err_buf))) {
            deleteLocalRef(env, jresp);
            return dup_error_json(err_buf[0] ? err_buf : "Failed to read dispatch response string.");
        }
        if (utf) {
            result = strdup(utf);
            releaseStringUTFChars(env, jresp, utf);
        }
        deleteLocalRef(env, jresp);
    }

    if (!result) {
        result = dup_error_json("Empty response from JVM host.");
    }
    return result;
}

static void *jvm_worker_main(void *arg) {
    (void)arg;
    pthread_setname_np("anitail.jvm.worker");
    fprintf(stderr, "[JVMBridge] Dedicated JVM worker pthread started (stack=%zu MB).\n",
            kJvmWorkerStackSize / (1024 * 1024));
    fflush(stderr);

    pthread_mutex_lock(&g_worker_mutex);
    for (;;) {
        while (g_pending_job == NULL) {
            pthread_cond_wait(&g_worker_cond, &g_worker_mutex);
        }

        JvmWorkerJob *job = g_pending_job;
        g_pending_job = NULL;
        pthread_mutex_unlock(&g_worker_mutex);

        switch (job->kind) {
            case JVM_CMD_START:
                job->rc = worker_do_start(
                    job->java_home,
                    job->host_jar_path,
                    job->data_dir,
                    job->err_buf,
                    job->err_buf_len
                );
                if (job->rc == 0) {
                    /* Also pre-verify host class load so errors surface early if host JAR is broken */
                    char cls_err[512] = {0};
                    if (worker_ensure_host_class(cls_err, sizeof(cls_err)) != 0) {
                        fprintf(stderr, "[JVMBridge] Note: host class pre-check returned: %s\n", cls_err);
                        fflush(stderr);
                    }
                }
                break;

            case JVM_CMD_GET_JAVA_VERSION:
                job->rc = worker_do_get_java_version(
                    job->out_buf,
                    job->out_buf_len,
                    job->err_buf,
                    job->err_buf_len
                );
                break;

            case JVM_CMD_SELFTEST_HOST_PING:
                job->rc = worker_do_selftest_host_ping(
                    job->out_buf,
                    job->out_buf_len,
                    job->err_buf,
                    job->err_buf_len
                );
                break;

            case JVM_CMD_DISPATCH:
                job->dispatch_result = worker_do_dispatch(job->request_json);
                job->rc = 0;
                break;

            default:
                job->rc = -99;
                break;
        }

        pthread_mutex_lock(&g_worker_mutex);
        job->done = true;
        pthread_cond_signal(&g_done_cond);
    }
    return NULL;
}

static int ensure_worker_thread(char *err_buf, int err_buf_len) {
    if (g_worker_started) return 0;

    pthread_attr_t attr;
    if (pthread_attr_init(&attr) != 0) {
        write_err(err_buf, err_buf_len, "pthread_attr_init failed.");
        return -20;
    }
    int s_rc = pthread_attr_setstacksize(&attr, kJvmWorkerStackSize);
    if (s_rc != 0) {
        fprintf(stderr, "[JVMBridge] WARNING: pthread_attr_setstacksize(%zu) failed: %d\n", kJvmWorkerStackSize, s_rc);
        fflush(stderr);
    }

    int t_rc = pthread_create(&g_worker_thread, &attr, jvm_worker_main, NULL);
    pthread_attr_destroy(&attr);
    if (t_rc != 0) {
        char msg[128];
        snprintf(msg, sizeof(msg), "pthread_create(24MB stack) failed: %d", t_rc);
        jvm_log_line(msg);
        write_err(err_buf, err_buf_len, msg);
        return -21;
    }

    g_worker_started = true;
    return 0;
}

static int submit_worker_job(JvmWorkerJob *job) {
    pthread_mutex_lock(&g_call_mutex);

    if (ensure_worker_thread(job->err_buf, job->err_buf_len) != 0) {
        pthread_mutex_unlock(&g_call_mutex);
        return -21;
    }

    pthread_mutex_lock(&g_worker_mutex);
    job->done = false;
    g_pending_job = job;
    pthread_cond_signal(&g_worker_cond);
    while (!job->done) {
        pthread_cond_wait(&g_done_cond, &g_worker_mutex);
    }
    pthread_mutex_unlock(&g_worker_mutex);

    pthread_mutex_unlock(&g_call_mutex);
    return job->rc;
}

/* ============================================================================
 * Public C API (called from Swift on background queues — always marshals to
 * the single 24 MB stack JVM worker pthread).
 * ============================================================================ */

int anitail_jvm_start(
    const char *java_home,
    const char *host_jar_path,
    const char *data_dir,
    char *err_buf,
    int err_buf_len
) {
    if (err_buf && err_buf_len > 0) err_buf[0] = '\0';
    JvmWorkerJob job;
    memset(&job, 0, sizeof(job));
    job.kind = JVM_CMD_START;
    job.java_home = java_home;
    job.host_jar_path = host_jar_path;
    job.data_dir = data_dir;
    job.err_buf = err_buf;
    job.err_buf_len = err_buf_len;
    return submit_worker_job(&job);
}

int anitail_jvm_get_java_version(
    char *out_buf,
    int out_buf_len,
    char *err_buf,
    int err_buf_len
) {
    if (out_buf && out_buf_len > 0) out_buf[0] = '\0';
    if (err_buf && err_buf_len > 0) err_buf[0] = '\0';
    JvmWorkerJob job;
    memset(&job, 0, sizeof(job));
    job.kind = JVM_CMD_GET_JAVA_VERSION;
    job.out_buf = out_buf;
    job.out_buf_len = out_buf_len;
    job.err_buf = err_buf;
    job.err_buf_len = err_buf_len;
    return submit_worker_job(&job);
}

int anitail_jvm_selftest_host_ping(
    char *out_buf,
    int out_buf_len,
    char *err_buf,
    int err_buf_len
) {
    if (out_buf && out_buf_len > 0) out_buf[0] = '\0';
    if (err_buf && err_buf_len > 0) err_buf[0] = '\0';
    JvmWorkerJob job;
    memset(&job, 0, sizeof(job));
    job.kind = JVM_CMD_SELFTEST_HOST_PING;
    job.out_buf = out_buf;
    job.out_buf_len = out_buf_len;
    job.err_buf = err_buf;
    job.err_buf_len = err_buf_len;
    return submit_worker_job(&job);
}

char *anitail_jvm_dispatch(const char *request_json) {
    char err_buf[512] = {0};
    JvmWorkerJob job;
    memset(&job, 0, sizeof(job));
    job.kind = JVM_CMD_DISPATCH;
    job.request_json = request_json;
    job.err_buf = err_buf;
    job.err_buf_len = sizeof(err_buf);
    submit_worker_job(&job);
    if (job.dispatch_result) {
        return job.dispatch_result;
    }
    return dup_error_json(err_buf[0] ? err_buf : "JVM worker dispatch failed.");
}

void anitail_jvm_free_string(char *ptr) {
    if (ptr) {
        free(ptr);
    }
}
