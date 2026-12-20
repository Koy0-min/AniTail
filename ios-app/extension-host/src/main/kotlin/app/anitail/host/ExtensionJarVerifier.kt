package app.anitail.host

import org.objectweb.asm.ClassReader
import org.objectweb.asm.ClassVisitor
import org.objectweb.asm.MethodVisitor
import org.objectweb.asm.Opcodes
import org.objectweb.asm.Type
import java.io.File
import java.util.LinkedHashMap
import java.util.LinkedHashSet
import java.util.zip.ZipFile

/**
 * Bytecode-level verifier for translated extension JARs.
 *
 * Scans every class in an extension JAR and checks that every referenced external class
 * and method signature resolves against the host classpath (and JAR classloader).
 * Throws [IllegalStateException] with a complete list of unresolved references if any are missing.
 */
object ExtensionJarVerifier {
    data class VerificationResult(
        val scannedClasses: Int,
        val checkedExternalClasses: Int,
        val checkedExternalMethods: Int,
        val missingClasses: List<String>,
        val missingMethods: List<String>,
    ) {
        val ok: Boolean get() = missingClasses.isEmpty() && missingMethods.isEmpty()
    }

    private data class MethodRef(
        val ownerInternal: String,
        val name: String,
        val descriptor: String,
    )

    private val polymorphicOwners = setOf(
        "java/lang/invoke/MethodHandle",
        "java/lang/invoke/VarHandle",
    )

    fun verifyJar(jarFile: File, loader: ClassLoader): VerificationResult {
        require(jarFile.exists()) { "JAR not found: ${jarFile.absolutePath}" }

        val jarInternalNames = HashSet<String>()
        val classBytes = ArrayList<Pair<String, ByteArray>>()

        ZipFile(jarFile).use { zip ->
            val entries = zip.entries()
            while (entries.hasMoreElements()) {
                val entry = entries.nextElement()
                if (entry.isDirectory || !entry.name.endsWith(".class") || entry.name.startsWith("META-INF/")) {
                    continue
                }
                val internalName = entry.name.removeSuffix(".class")
                jarInternalNames.add(internalName)
                zip.getInputStream(entry).use { input ->
                    classBytes.add(internalName to input.readBytes())
                }
            }
        }

        // externalInternalName -> first caller
        val externalClassRefs = LinkedHashMap<String, String>()
        // MethodRef -> first caller
        val externalMethodRefs = LinkedHashMap<MethodRef, String>()

        fun recordClassInternal(internalName: String?, caller: String) {
            if (internalName.isNullOrEmpty()) return
            var target = internalName
            if (target.startsWith("[")) {
                val elemType = Type.getType(target).elementType
                if (elemType.sort != Type.OBJECT) return
                target = elemType.internalName
            }
            if (target in jarInternalNames) return
            externalClassRefs.putIfAbsent(target, caller)
        }

        for ((internalName, bytes) in classBytes) {
            val callerDot = internalName.replace('/', '.')
            val reader = ClassReader(bytes)
            reader.accept(
                object : ClassVisitor(Opcodes.ASM9) {
                    override fun visit(
                        version: Int,
                        access: Int,
                        name: String?,
                        signature: String?,
                        superName: String?,
                        interfaces: Array<out String>?,
                    ) {
                        recordClassInternal(superName, callerDot)
                        interfaces?.forEach { recordClassInternal(it, callerDot) }
                    }

                    override fun visitMethod(
                        access: Int,
                        methodName: String?,
                        descriptor: String?,
                        signature: String?,
                        exceptions: Array<out String>?,
                    ): MethodVisitor {
                        val methodCaller = "$callerDot.${methodName ?: "<unknown>"}"
                        return object : MethodVisitor(Opcodes.ASM9) {
                            override fun visitTypeInsn(opcode: Int, type: String?) {
                                recordClassInternal(type, methodCaller)
                            }

                            override fun visitFieldInsn(
                                opcode: Int,
                                owner: String?,
                                name: String?,
                                desc: String?,
                            ) {
                                recordClassInternal(owner, methodCaller)
                            }

                            override fun visitMethodInsn(
                                opcode: Int,
                                owner: String?,
                                name: String?,
                                desc: String?,
                                isInterface: Boolean,
                            ) {
                                if (owner == null || name == null || desc == null) return
                                if (name == "<clinit>") return
                                recordClassInternal(owner, methodCaller)
                                if (!owner.startsWith("[")) {
                                    externalMethodRefs.putIfAbsent(MethodRef(owner, name, desc), methodCaller)
                                }
                            }

                            override fun visitLdcInsn(value: Any?) {
                                if (value is Type) {
                                    if (value.sort == Type.OBJECT) {
                                        recordClassInternal(value.internalName, methodCaller)
                                    } else if (value.sort == Type.ARRAY && value.elementType.sort == Type.OBJECT) {
                                        recordClassInternal(value.elementType.internalName, methodCaller)
                                    }
                                }
                            }
                        }
                    }
                },
                ClassReader.SKIP_DEBUG or ClassReader.SKIP_FRAMES,
            )
        }

        val resolvedClasses = HashMap<String, Class<*>>()
        val missingClasses = ArrayList<String>()

        fun resolveClass(internalName: String, caller: String): Class<*>? {
            resolvedClasses[internalName]?.let { return it }
            val binaryName = internalName.replace('/', '.')
            return try {
                Class.forName(binaryName, false, loader).also { resolvedClasses[internalName] = it }
            } catch (t: Throwable) {
                missingClasses.add("$binaryName (referenced by $caller) -> ${t.javaClass.simpleName}: ${t.message}")
                null
            }
        }

        for ((internalName, caller) in externalClassRefs) {
            resolveClass(internalName, caller)
        }

        val missingMethods = ArrayList<String>()
        var checkedMethods = 0

        for ((ref, caller) in externalMethodRefs) {
            if (ref.ownerInternal in polymorphicOwners) continue
            val ownerClass: Class<*> = resolvedClasses[ref.ownerInternal]
                ?: (if (ref.ownerInternal in jarInternalNames) resolveClass(ref.ownerInternal, caller) else null)
                ?: continue
            checkedMethods++
            val found = if (ref.name == "<init>") {
                hasConstructor(ownerClass, ref.descriptor)
            } else {
                hasMethod(ownerClass, ref.name, ref.descriptor)
            }
            if (!found) {
                val ownerDot = ref.ownerInternal.replace('/', '.')
                missingMethods.add("$ownerDot.${ref.name}${ref.descriptor} (called from $caller)")
            }
        }

        val result = VerificationResult(
            scannedClasses = classBytes.size,
            checkedExternalClasses = externalClassRefs.size,
            checkedExternalMethods = checkedMethods,
            missingClasses = missingClasses,
            missingMethods = missingMethods,
        )

        if (result.ok) {
            println(
                "[JarVerifier] OK ${jarFile.name}: ${result.scannedClasses} class(es), " +
                    "${result.checkedExternalClasses} external class ref(s), " +
                    "${result.checkedExternalMethods} external method ref(s) all resolved."
            )
        } else {
            val sb = StringBuilder()
            sb.appendLine(
                "[JarVerifier] FAILED ${jarFile.name}: " +
                    "${missingClasses.size} missing class(es), ${missingMethods.size} missing method(s)"
            )
            missingClasses.forEach { sb.appendLine("  MISSING CLASS:  $it") }
            missingMethods.forEach { sb.appendLine("  MISSING METHOD: $it") }
            System.err.print(sb.toString())
            throw IllegalStateException(
                "Extension JAR verification failed for ${jarFile.name}: " +
                    "${missingClasses.size} missing class(es), ${missingMethods.size} missing method(s). " +
                    (missingClasses.firstOrNull() ?: missingMethods.firstOrNull() ?: "")
            )
        }

        return result
    }

    private fun hasConstructor(clazz: Class<*>, descriptor: String): Boolean {
        return try {
            clazz.declaredConstructors.any { Type.getConstructorDescriptor(it) == descriptor }
        } catch (_: Throwable) {
            false
        }
    }

    private fun hasMethod(startClass: Class<*>, name: String, descriptor: String): Boolean {
        val visited = LinkedHashSet<Class<*>>()
        val queue = ArrayDeque<Class<*>>()
        queue.add(startClass)

        while (queue.isNotEmpty()) {
            val current = queue.removeFirst()
            if (!visited.add(current)) continue

            val matched = try {
                current.declaredMethods.any { it.name == name && Type.getMethodDescriptor(it) == descriptor }
            } catch (_: Throwable) {
                false
            }
            if (matched) return true

            current.superclass?.let { queue.add(it) }
            current.interfaces.forEach { queue.add(it) }
            if (current.isInterface && Any::class.java !in visited) {
                queue.add(Any::class.java)
            }
        }
        return false
    }
}
