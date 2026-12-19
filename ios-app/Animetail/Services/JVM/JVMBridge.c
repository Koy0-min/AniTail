#include "JVMBridge.h"

#include <dlfcn.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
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
 * Offset-accurate JNIEnv function table up to the methods we call:
 * FindClass (6), ExceptionOccurred (15), ExceptionClear (17), NewGlobalRef (21),
 * DeleteLocalRef (23), GetStaticMethodID (113), CallStaticObjectMethodA (116),
 * NewStringUTF (167), GetStringUTFChars (169), ReleaseStringUTFChars (170).
 */
struct JNINativeInterface_ {
    void *slots[172];
};

typedef jclass (*FnFindClass)(JNIEnv *env, const char *name);
typedef jobject (*FnExceptionOccurred)(JNIEnv *env);
typedef void (*FnExceptionClear)(JNIEnv *env);
typedef jobject (*FnNewGlobalRef)(JNIEnv *env, jobject lobj);
typedef void (*FnDeleteLocalRef)(JNIEnv *env, jobject obj);
typedef jmethodID (*FnGetStaticMethodID)(JNIEnv *env, jclass clazz, const char *name, const char *sig);
typedef jobject (*FnCallStaticObjectMethodA)(JNIEnv *env, jclass clazz, jmethodID methodID, const jvalue *args);
typedef jstring (*FnNewStringUTF)(JNIEnv *env, const char *utf);
typedef const char *(*FnGetStringUTFChars)(JNIEnv *env, jstring str, jboolean *isCopy);
typedef void (*FnReleaseStringUTFChars)(JNIEnv *env, jstring str, const char *chars);

typedef jint (*FnJNI_CreateJavaVM)(JavaVM **pvm, void **penv, void *args);

static pthread_mutex_t g_jvm_mutex = PTHREAD_MUTEX_INITIALIZER;
static void *g_libjvm_handle = NULL;
static JavaVM *g_vm = NULL;
static jclass g_host_class = NULL;
static jmethodID g_dispatch_method = NULL;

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
    /* 1) Static link check (if OpenJDK static libs were linked directly into the binary) */
    FnJNI_CreateJavaVM fn = (FnJNI_CreateJavaVM)dlsym(RTLD_DEFAULT, "JNI_CreateJavaVM");
    if (fn) return fn;

    /* 2) Already dlopen'd handle */
    if (g_libjvm_handle) {
        fn = (FnJNI_CreateJavaVM)dlsym(g_libjvm_handle, "JNI_CreateJavaVM");
        if (fn) return fn;
    }

    /* 3) Dynamic load from bundled java_bundle */
    if (!java_home || java_home[0] == '\0') {
        return NULL;
    }

    /* Preload libjli.dylib if bundled so libjvm.dylib symbols resolve cleanly */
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

static void write_err(char *buf, int len, const char *msg) {
    if (buf && len > 0) {
        snprintf(buf, (size_t)len, "%s", msg);
    }
}

int anitail_jvm_start(
    const char *java_home,
    const char *host_jar_path,
    const char *data_dir,
    char *err_buf,
    int err_buf_len
) {
    pthread_mutex_lock(&g_jvm_mutex);
    if (g_vm != NULL && g_host_class != NULL && g_dispatch_method != NULL) {
        pthread_mutex_unlock(&g_jvm_mutex);
        return 0;
    }

    if (java_home && java_home[0] != '\0') {
        setenv("JAVA_HOME", java_home, 1);
    }

    char dl_err[512] = {0};
    FnJNI_CreateJavaVM create_vm = resolve_create_java_vm(java_home, dl_err, sizeof(dl_err));
    if (!create_vm) {
        write_err(err_buf, err_buf_len, dl_err[0] ? dl_err : "Embedded OpenJDK runtime is not bundled in this build.");
        pthread_mutex_unlock(&g_jvm_mutex);
        return -1;
    }

    char opt_home[1024];
    char opt_libpath[1024];
    char opt_cp[1024];
    char opt_data[1024];
    char opt_tmp[1024];
    char opt_user_home[1024];
    char opt_truststore[1024];
    snprintf(opt_home, sizeof(opt_home), "-Djava.home=%s", java_home ? java_home : "");
    snprintf(opt_libpath, sizeof(opt_libpath), "-Djava.library.path=%s/lib", java_home ? java_home : "");
    snprintf(opt_cp, sizeof(opt_cp), "-Djava.class.path=%s", host_jar_path ? host_jar_path : "");
    snprintf(opt_data, sizeof(opt_data), "-Danitail.data.dir=%s", data_dir ? data_dir : "");
    snprintf(opt_tmp, sizeof(opt_tmp), "-Djava.io.tmpdir=%s", data_dir ? data_dir : "/tmp");
    snprintf(opt_user_home, sizeof(opt_user_home), "-Duser.home=%s", data_dir ? data_dir : "/tmp");
    snprintf(opt_truststore, sizeof(opt_truststore), "-Djavax.net.ssl.trustStore=%s/lib/security/cacerts", java_home ? java_home : "");

    JavaVMOption options[] = {
        { "-Xint", NULL },                    /* Pure interpreter mode: works on stock iOS without JIT */
        { "-Xmx256m", NULL },
        { "-Xms32m", NULL },
        { "-XX:+UseSerialGC", NULL },         /* Low memory footprint & minimal GC threads on iOS */
        { "-XX:-UseCompressedOops", NULL },
        { "-XX:-UsePerfData", NULL },         /* Avoid /tmp/hsperfdata mmap in iOS sandbox */
        { "-XX:+DisableAttachMechanism", NULL }, /* Avoid /tmp/.java_pid socket in iOS sandbox */
        { "-Djava.awt.headless=true", NULL },
        { opt_home, NULL },
        { opt_libpath, NULL },
        { opt_cp, NULL },
        { opt_data, NULL },
        { opt_tmp, NULL },
        { opt_user_home, NULL },
        { opt_truststore, NULL },
        { "-Djavax.net.ssl.trustStorePassword=changeit", NULL },
    };

    JavaVMInitArgs vm_args;
    vm_args.version = JNI_VERSION_1_8;
    vm_args.nOptions = (jint)(sizeof(options) / sizeof(options[0]));
    vm_args.options = options;
    vm_args.ignoreUnrecognized = 1;

    JNIEnv *env = NULL;
    jint rc = create_vm(&g_vm, (void **)&env, &vm_args);
    if (rc != JNI_OK || g_vm == NULL || env == NULL) {
        char msg[128];
        snprintf(msg, sizeof(msg), "JNI_CreateJavaVM failed with code %d", (int)rc);
        write_err(err_buf, err_buf_len, msg);
        pthread_mutex_unlock(&g_jvm_mutex);
        return (int)rc;
    }

    FnFindClass findClass = (FnFindClass)(*env)->slots[6];
    FnNewGlobalRef newGlobalRef = (FnNewGlobalRef)(*env)->slots[21];
    FnDeleteLocalRef deleteLocalRef = (FnDeleteLocalRef)(*env)->slots[23];
    FnGetStaticMethodID getStaticMethodID = (FnGetStaticMethodID)(*env)->slots[113];
    FnExceptionClear exceptionClear = (FnExceptionClear)(*env)->slots[17];

    jclass local_cls = findClass(env, "app/anitail/host/AniTailExtensionHost");
    if (!local_cls) {
        exceptionClear(env);
        write_err(err_buf, err_buf_len, "Could not find app.anitail.host.AniTailExtensionHost in host JAR.");
        pthread_mutex_unlock(&g_jvm_mutex);
        return -2;
    }

    g_host_class = (jclass)newGlobalRef(env, local_cls);
    deleteLocalRef(env, local_cls);

    g_dispatch_method = getStaticMethodID(
        env,
        g_host_class,
        "dispatch",
        "(Ljava/lang/String;)Ljava/lang/String;"
    );
    if (!g_dispatch_method) {
        exceptionClear(env);
        write_err(err_buf, err_buf_len, "Could not resolve AniTailExtensionHost.dispatch(String).");
        pthread_mutex_unlock(&g_jvm_mutex);
        return -3;
    }

    pthread_mutex_unlock(&g_jvm_mutex);
    return 0;
}

static char *dup_error_json(const char *msg) {
    size_t len = strlen(msg) + 64;
    char *out = (char *)malloc(len);
    if (!out) return NULL;
    snprintf(out, len, "{\"ok\":false,\"error\":\"%s\"}", msg);
    return out;
}

char *anitail_jvm_dispatch(const char *request_json) {
    if (!g_vm || !g_host_class || !g_dispatch_method) {
        return dup_error_json("JVM extension host is not started.");
    }

    JNIEnv *env = NULL;
    bool did_attach = false;
    jint env_rc = (*g_vm)->GetEnv(g_vm, (void **)&env, JNI_VERSION_1_8);
    if (env_rc != JNI_OK || env == NULL) {
        if ((*g_vm)->AttachCurrentThread(g_vm, (void **)&env, NULL) != JNI_OK || env == NULL) {
            return dup_error_json("Failed to attach thread to JVM.");
        }
        did_attach = true;
    }

    FnNewStringUTF newStringUTF = (FnNewStringUTF)(*env)->slots[167];
    FnGetStringUTFChars getStringUTFChars = (FnGetStringUTFChars)(*env)->slots[169];
    FnReleaseStringUTFChars releaseStringUTFChars = (FnReleaseStringUTFChars)(*env)->slots[170];
    FnCallStaticObjectMethodA callStaticObjectMethodA = (FnCallStaticObjectMethodA)(*env)->slots[116];
    FnExceptionOccurred exceptionOccurred = (FnExceptionOccurred)(*env)->slots[15];
    FnExceptionClear exceptionClear = (FnExceptionClear)(*env)->slots[17];
    FnDeleteLocalRef deleteLocalRef = (FnDeleteLocalRef)(*env)->slots[23];

    jstring jreq = newStringUTF(env, request_json ? request_json : "{}");
    jvalue arg;
    arg.l = jreq;

    jstring jresp = (jstring)callStaticObjectMethodA(env, g_host_class, g_dispatch_method, &arg);
    deleteLocalRef(env, jreq);

    char *result = NULL;
    if (exceptionOccurred(env)) {
        exceptionClear(env);
        result = dup_error_json("Unhandled JVM exception during dispatch.");
    } else if (jresp != NULL) {
        const char *utf = getStringUTFChars(env, jresp, NULL);
        if (utf) {
            result = strdup(utf);
            releaseStringUTFChars(env, jresp, utf);
        }
        deleteLocalRef(env, jresp);
    }

    if (!result) {
        result = dup_error_json("Empty response from JVM host.");
    }

    if (did_attach) {
        (*g_vm)->DetachCurrentThread(g_vm);
    }
    return result;
}

void anitail_jvm_free_string(char *ptr) {
    if (ptr) {
        free(ptr);
    }
}
