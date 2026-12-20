package app.anitail.host

import com.googlecode.d2j.dex.Dex2jar
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream
import java.util.zip.ZipEntry
import java.util.zip.ZipFile
import java.util.zip.ZipOutputStream

/**
 * Converts an Android `.apk` (containing `classes.dex` / `classes2.dex`) into
 * a standard JVM `.jar` file on-device using dex2jar's Dex2jar translator.
 * Streams one `.dex` file at a time and removes temporary files immediately to minimize memory & disk use.
 */
object DexToJarConverter {
    private const val STREAM_BUFFER_SIZE = 8192

    fun convertApkToJar(apkFile: File, outputJar: File): File {
        require(apkFile.exists()) { "APK file not found: ${apkFile.absolutePath}" }
        outputJar.parentFile?.mkdirs()

        val tempDir = File(outputJar.parentFile, "d2j_tmp_${System.currentTimeMillis()}").apply { mkdirs() }
        try {
            val dexEntryNames = mutableListOf<String>()
            ZipFile(apkFile).use { zip ->
                val entries = zip.entries()
                while (entries.hasMoreElements()) {
                    val entry = entries.nextElement()
                    if (!entry.isDirectory && entry.name.endsWith(".dex")) {
                        dexEntryNames.add(entry.name)
                    }
                }
            }

            require(dexEntryNames.isNotEmpty()) { "No classes*.dex found inside ${apkFile.name}" }
            println("[Dex2Jar] Found ${dexEntryNames.size} dex file(s) in ${apkFile.name}: $dexEntryNames")

            if (dexEntryNames.size == 1) {
                val dexFile = extractSingleEntry(apkFile, dexEntryNames.first(), tempDir)
                try {
                    println("[Dex2Jar] Translating ${dexFile.name} (${dexFile.length()} bytes)...")
                    Dex2jar.from(dexFile)
                        .skipDebug(true)
                        .to(outputJar.toPath())
                    println("[Dex2Jar] Wrote ${outputJar.name} (${outputJar.length()} bytes)")
                } finally {
                    dexFile.delete()
                }
                return outputJar
            }

            // Multi-dex APK: extract and translate one dex at a time, then stream-merge into outputJar.
            val seen = HashSet<String>()
            ZipOutputStream(BufferedOutputStream(FileOutputStream(outputJar), STREAM_BUFFER_SIZE)).use { out ->
                val buf = ByteArray(STREAM_BUFFER_SIZE)
                for ((idx, entryName) in dexEntryNames.withIndex()) {
                    val dexFile = extractSingleEntry(apkFile, entryName, tempDir)
                    val partJar = File(tempDir, "part_$idx.jar")
                    try {
                        println("[Dex2Jar] Translating [$idx/${dexEntryNames.size}] ${dexFile.name} (${dexFile.length()} bytes)...")
                        Dex2jar.from(dexFile)
                            .skipDebug(true)
                            .to(partJar.toPath())
                        dexFile.delete()

                        ZipFile(partJar).use { zip ->
                            val entries = zip.entries()
                            while (entries.hasMoreElements()) {
                                val entry = entries.nextElement()
                                if (entry.isDirectory || !seen.add(entry.name)) continue
                                out.putNextEntry(ZipEntry(entry.name))
                                zip.getInputStream(entry).use { input ->
                                    while (true) {
                                        val read = input.read(buf)
                                        if (read <= 0) break
                                        out.write(buf, 0, read)
                                    }
                                }
                                out.closeEntry()
                            }
                        }
                    } finally {
                        dexFile.delete()
                        partJar.delete()
                    }
                }
            }
            println("[Dex2Jar] Merged multi-dex jar ${outputJar.name} (${outputJar.length()} bytes)")
            return outputJar
        } finally {
            tempDir.deleteRecursively()
        }
    }

    private fun extractSingleEntry(apkFile: File, entryName: String, tempDir: File): File {
        val outFile = File(tempDir, entryName.replace('/', '_'))
        val buf = ByteArray(STREAM_BUFFER_SIZE)
        ZipFile(apkFile).use { zip ->
            val entry = zip.getEntry(entryName)
                ?: throw IllegalStateException("DEX entry disappeared: $entryName")
            zip.getInputStream(entry).use { input ->
                BufferedOutputStream(FileOutputStream(outFile), STREAM_BUFFER_SIZE).use { output ->
                    while (true) {
                        val read = input.read(buf)
                        if (read <= 0) break
                        output.write(buf, 0, read)
                    }
                }
            }
        }
        return outFile
    }
}
