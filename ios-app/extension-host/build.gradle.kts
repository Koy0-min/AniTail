plugins {
    kotlin("jvm") version "2.0.21"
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

dependencies {
    implementation(kotlin("stdlib"))
    implementation(kotlin("reflect"))
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-core:1.8.1")
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.7.3")

    // Core libraries expected by Tachiyomi & Aniyomi extensions
    implementation("com.squareup.okhttp3:okhttp:4.12.0")
    implementation("org.jsoup:jsoup:1.18.1")
    implementation("io.reactivex:rxjava:1.3.8")
    implementation("com.google.code.gson:gson:2.11.0")
    implementation("com.github.inorichi.injekt:injekt-core:65b0440")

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
