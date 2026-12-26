val useCnMirrors =
    System.getenv("TALARIA_USE_CN_MIRRORS")?.equals("true", ignoreCase = true) == true ||
        System.getenv("PUB_HOSTED_URL")?.contains("flutter-io.cn", ignoreCase = true) == true ||
        System.getenv("PUB_HOSTED_URL")?.contains("tuna.tsinghua", ignoreCase = true) == true

allprojects {
    repositories {
        if (useCnMirrors) {
            maven { url = uri("https://maven.aliyun.com/repository/google") }
            maven { url = uri("https://maven.aliyun.com/repository/public") }
        }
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

tasks.register<Delete>("clean") {
    delete(rootProject.layout.buildDirectory)
}
