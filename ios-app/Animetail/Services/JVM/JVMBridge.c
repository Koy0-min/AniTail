#include "JVMBridge.h"

#include <dlfcn.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/*
 * Minimal JNI ABI definitions (matches standard OpenJDK jni.h for 64-bit arm64/x86_64)
 * so this C bridge compiles cleanly with or without OpenJDK headers staged in the repo.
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
 * DeleteLocalRef (23), GetStaticMethodID (113), CallStaticObjectMethod (114),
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
static JavaVM *g_vm = NULL;
static jclass g_host_class = NULL;
static jmethodID g_dispatch_method = NULL;

static FnJNI_CreateJavaVM resolve_create_java_vm(void) {
    return (FnJNI_CreateJavaVM)dlsym(RTLD_DEFAULT, "JNI_CreateJavaVM");
}

bool anitail_jvm_is_available(void) {
    return resolve_create_java_vm() != NULL;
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

    FnJNI_CreateJavaVM create_vm = resolve_create_java_vm();
    if (!create_vm) {
        write_err(err_buf, err_buf_len, "Embedded OpenJDK runtime is not linked in this build.");
        pthread_mutex_unlock(&g_jvm_mutex);
        return -1;
    }

    char opt_home[1024];
    char opt_cp[1024];
    char opt_data[1024];
    char opt_tmp[1024];
    snprintf(opt_home, sizeof(opt_home), "-Djava.home=%s", java_home ? java_home : "");
    snprintf(opt_cp, sizeof(opt_cp), "-Djava.class.path=%s", host_jar_path ? host_jar_path : "");
    snprintf(opt_data, sizeof(opt_data), "-Danitail.data.dir=%s", data_dir ? data_dir : "");
    snprintf(opt_tmp, sizeof(opt_tmp), "-Djava.io.tmpdir=%s", data_dir ? data_dir : "/tmp");

    JavaVMOption options[7];
    options[0].optionString = "-Xint"; /* Interpreter mode: iOS blocks JIT */
    options[0].extraInfo = NULL;
    options[1].optionString = "-Xmx256m";
    options[1].extraInfo = NULL;
    options[2].optionString = "-Xms32m";
    options[2].extraInfo = NULL;
    options[3].optionString = opt_home;
    options[3].extraInfo = NULL;
    options[4].optionString = opt_cp;
    options[4].extraInfo = NULL;
    options[5].optionString = opt_data;
    options[5].extraInfo = NULL;
    options[6].optionString = opt_tmp;
    options[6].extraInfo = NULL;

    JavaVMInitArgs vm_args;
    vm_args.version = JNI_VERSION_1_8;
    vm_args.nOptions = 7;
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
