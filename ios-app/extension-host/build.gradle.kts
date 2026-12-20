plugins {
    kotlin("jvm") version "2.3.21"
    kotlin("plugin.serialization") version "2.3.21"
    id("com.gradleup.shadow") version "8.3.5"
}

group = "app.anitail.ios"
version = "0.5.0"

repositories {
    mavenCentral()
    maven("https://jitpack.io")
}

java {
    toolchain {
        languageVersion.set(JavaLanguageVersion.of(17))
    }
}

kotlin {
    compilerOptions {
        freeCompilerArgs.add("-Xcontext-parameters")
    }
}

dependencies {
    implementation(kotlin("stdlib"))
    implementation(kotlin("reflect"))
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.11.0")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.11.0")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json-okio:1.11.0")

    // Core libraries expected by Tachiyomi & Aniyomi extensions
    implementation("com.squareup.okhttp3:okhttp:5.5.1")
    implementation("org.jsoup:jsoup:1.24.1")
    implementation("io.reactivex:rxjava:1.3.8")
    implementation("com.google.code.gson:gson:2.11.0")
    implementation("uy.kohesive.injekt:injekt-core:1.16.1")
    implementation("com.google.re2j:re2j:1.8")
    implementation("org.nanohttpd:nanohttpd:2.3.1")

    // Bytecode verification for loaded extension JARs
    implementation("org.ow2.asm:asm:9.7.1")

    // On-device APK (.dex) -> JAR (.class) bytecode translator
    implementation("com.github.pxb1988.dex2jar:dex-translator:v2.4")
}

tasks.shadowJar {
    archiveBaseName.set("anitail-extension-host")
    archiveClassifier.set("")
    archiveVersion.set("")
    mergeServiceFiles()
    exclude("META-INF/*.SF", "META-INF/*.DSA", "META-INF/*.RSA")
}
