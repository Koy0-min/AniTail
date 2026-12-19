package app.anitail.host

import com.googlecode.d2j.dex.Dex2jar
import java.io.File
import java.io.FileOutputStream
import java.util.zip.ZipEntry
import java.util.zip.ZipFile
import java.util.zip.ZipOutputStream

/**
 * Converts an Android `.apk` (containing `classes.dex` / `classes2.dex`) into
 * a standard JVM `.jar` file on-device using dex2jar's Dex2jar translator.
 */
object DexToJarConverter {

    fun convertApkToJar(apkFile: File, outputJar: File): File {
        require(apkFile.exists()) { "APK file not found: ${apkFile.absolutePath}" }
        outputJar.parentFile?.mkdirs()

        val tempDir = File(outputJar.parentFile, "d2j_tmp_${System.currentTimeMillis()}").apply { mkdirs() }
        try {
            val dexFiles = mutableListOf<File>()
            ZipFile(apkFile).use { zip ->
                val entries = zip.entries()
                while (entries.hasMoreElements()) {
                    val entry = entries.nextElement()
                    if (!entry.isDirectory && entry.name.endsWith(".dex")) {
                        val out = File(tempDir, entry.name.replace('/', '_'))
                        zip.getInputStream(entry).use { input ->
                            FileOutputStream(out).use { output -> input.copyTo(output) }
                        }
                        dexFiles.add(out)
                    }
                }
            }

            require(dexFiles.isNotEmpty()) { "No classes*.dex found inside ${apkFile.name}" }

            if (dexFiles.size == 1) {
                Dex2jar.from(dexFiles.first())
                    .reUseReg(false)
                    .topoLogicalSort(true)
                    .skipDebug(true)
                    .optimizeSynchronized(false)
                    .printIR(false)
                    .noCode(false)
                    .to(outputJar.toPath())
                return outputJar
            }

            // Multi-dex APK: translate each dex to a temp jar, then merge into outputJar
            val partialJars = dexFiles.mapIndexed { idx, dex ->
                val part = File(tempDir, "part_$idx.jar")
                Dex2jar.from(dex)
                    .skipDebug(true)
                    .to(part.toPath())
                part
            }
            mergeJars(partialJars, outputJar)
            return outputJar
        } finally {
            tempDir.deleteRecursively()
        }
    }

    private fun mergeJars(jars: List<File>, outputJar: File) {
        val seen = HashSet<String>()
        ZipOutputStream(FileOutputStream(outputJar)).use { out ->
            for (jar in jars) {
                ZipFile(jar).use { zip ->
                    val entries = zip.entries()
                    while (entries.hasMoreElements()) {
                        val entry = entries.nextElement()
                        if (entry.isDirectory || !seen.add(entry.name)) continue
                        out.putNextEntry(ZipEntry(entry.name))
                        zip.getInputStream(entry).use { it.copyTo(out) }
                        out.closeEntry()
                    }
                }
            }
        }
    }
}
