// NetRunner for Android. One product with the iPhone and desktop clients: the `contracts`
// module implements the same plan-graph and gateway contracts (Docs/contracts/) and is tested
// against the same fixtures.
pluginManagement {
    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
        google()
        mavenCentral()
    }
}

rootProject.name = "NetRunnerAndroid"
include(":contracts", ":app")
