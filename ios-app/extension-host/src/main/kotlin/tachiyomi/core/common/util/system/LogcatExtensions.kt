package tachiyomi.core.common.util.system

import logcat.LogPriority

inline fun Any.logcat(
    priority: LogPriority = LogPriority.DEBUG,
    throwable: Throwable? = null,
    tag: String? = null,
    message: () -> String,
) {
    val label = tag ?: this::class.java.simpleName
    val out = if (priority.priorityInt >= LogPriority.ERROR.priorityInt) System.err else System.out
    out.println("[$priority/$label] ${message()}")
    throwable?.printStackTrace(out)
}
