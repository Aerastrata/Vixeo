allprojects {
    repositories {
        google()
        mavenCentral()
    }
}

val newBuildDir: Directory =
    rootProject.layout.buildDirectory
        .dir("../../build")
        .get()
rootProject.layout.buildDirectory.value(newBuildDir)

subprojects {
    val newSubprojectBuildDir: Directory = newBuildDir.dir(project.name)
    project.layout.buildDirectory.value(newSubprojectBuildDir)
}
subprojects {
    project.evaluationDependsOn(":app")
}

// flutter_js's Android module still targets Kotlin 1.8 while its Java compiles
// to 11, which AGP rejects outright ("Inconsistent JVM-target compatibility").
// Pin every subproject's Java *and* Kotlin target to 17 — the same pair the app
// module uses — so a plugin's own stale settings can't break the build.
tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
