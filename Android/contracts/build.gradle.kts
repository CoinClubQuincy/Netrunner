// Pure Kotlin (JVM) port of NetRunner's shared contracts. No Android dependency, so the rules
// run in plain JVM tests against Docs/contracts/fixtures, exactly as Swift and TypeScript do.
plugins {
    id("org.jetbrains.kotlin.jvm")
    id("org.jetbrains.kotlin.plugin.serialization")
}

kotlin {
    jvmToolchain(17)
}

dependencies {
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.7.3")
    testImplementation(kotlin("test"))
    testImplementation("org.junit.jupiter:junit-jupiter:5.11.3")
    testRuntimeOnly("org.junit.platform:junit-platform-launcher")
}

tasks.test {
    useJUnitPlatform()
    // The shared fixtures live with the contract documentation, outside this Gradle project.
    systemProperty("netrunner.fixtures", rootDir.resolve("../Docs/contracts/fixtures").absolutePath)
    inputs.dir(rootDir.resolve("../Docs/contracts/fixtures"))
}
