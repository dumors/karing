import java.util.Base64
import java.util.Properties
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

var dartEnvironmentVariables = mutableMapOf("publish" to false)

if (project.hasProperty("dart-defines")) {
    dartEnvironmentVariables.putAll(
            (project.property("dart-defines") as String).split(',').associate { entry ->
                val pair = String(Base64.getDecoder().decode(entry)).split('=')
                pair.first() to (pair.last() == "true")
            }
    )
}


android {
    namespace = "com.dumors.easylink"
    compileSdkVersion = "android-37.2"
    buildToolsVersion = "37.0.0"
    ndkVersion = "28.2.13676358" // flutter.ndkVersion

    lint {
        checkReleaseBuilds = false
        abortOnError = false
    }

    packagingOptions {
        jniLibs {
            useLegacyPackaging = true
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        applicationId = "com.dumors.easylink"
        minSdk = 26 // apk size(android:extractNativeLibs):
        // https://github.com/flutter/website/blob/ada9edc19074cce17e92b129eec0759bad7c3c7c/src/content/platform-integration/android/c-interop.md?plain=1#L180
        targetSdk = 35
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // EasyLink signing, in priority order:
    // 1. release key from environment (CI secrets) or a local
    //    android/key.properties pointing at a keystore OUTSIDE the repo;
    // 2. the fixed in-repo DEBUG keystore android/easylink-debug.jks,
    //    so every CI build shares one signature and upgrades in place
    //    (previously each CI run generated a random debug key and every
    //    install required uninstalling first). That key is public and
    //    for debug/test builds only -- never a release key.
    // The stock per-machine debug key is no longer used for release.
    val keystoreProps = Properties()
    val keystoreFile = rootProject.file("./key.properties")
    if (keystoreFile.exists()) {
        keystoreFile.inputStream().use(keystoreProps::load)
    }
    fun signingValue(env: String, prop: String): String? =
            System.getenv(env) ?: keystoreProps.getProperty(prop)
    val releaseStore = signingValue("EASYLINK_KEYSTORE", "storeFile.release")
    val hasReleaseSigning = releaseStore != null && file(releaseStore).exists()

    val fixedDebugStore = rootProject.file("./easylink-debug.jks")
    val hasFixedDebugSigning = !hasReleaseSigning && fixedDebugStore.exists()

    signingConfigs {
        if (hasFixedDebugSigning) {
            create("fixedDebug") {
                storeFile = fixedDebugStore
                storePassword = "easylink-debug"
                keyAlias = "easylink-debug"
                keyPassword = "easylink-debug"
            }
        }
        if (hasReleaseSigning) {
            create("release") {
                storeFile = file(releaseStore!!)
                storePassword = signingValue("EASYLINK_STORE_PASSWORD", "storePassword.release")
                keyAlias = signingValue("EASYLINK_KEY_ALIAS", "keyAlias.release")
                keyPassword = signingValue("EASYLINK_KEY_PASSWORD", "keyPassword.release")
            }
        }
    }

    buildTypes {
        named("debug") { ndk { abiFilters += listOf("armeabi-v7a", "arm64-v8a", "x86_64", "x86") } }
        named("profile") {
            signingConfig = when {
                hasReleaseSigning -> signingConfigs.getByName("release")
                hasFixedDebugSigning -> signingConfigs.getByName("fixedDebug")
                else -> signingConfigs.getByName("debug")
            }
            ndk { abiFilters += listOf("armeabi-v7a", "arm64-v8a", "x86_64", "x86") }
        }
        named("release") {
            // packagingOptions {
            //   doNotStrip = '**/*.so'
            // }
            // shrinkResources = true
            // proguardFiles = getDefaultProguardFile('proguard-android-optimize.txt'),
            // 'proguard-rules.pro'
            signingConfig = when {
                hasReleaseSigning -> signingConfigs.getByName("release")
                hasFixedDebugSigning -> signingConfigs.getByName("fixedDebug")
                else -> signingConfigs.getByName("debug")
            }
            ndk {
                abiFilters.clear()
                abiFilters += listOf("armeabi-v7a", "arm64-v8a")
                // debugSymbolLevel = 'FULL'
            }
        }
    }
    splits {
        abi {
            isEnable = true
            isUniversalApk = true
            reset()
            include("armeabi-v7a", "arm64-v8a")
        }
    }
}

kotlin { compilerOptions { jvmTarget.set(JvmTarget.JVM_17) } }

androidComponents {
    onVariants { variant ->
        if (variant.buildType == "release") {
            variant.packaging.jniLibs.excludes.add("**/x86_64/**")
        }
    }
}

flutter { source = "../.." }

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    implementation("androidx.browser:browser:1.8.0")
}

configurations.configureEach {
    resolutionStrategy.force(
            "androidx.browser:browser:1.8.0",
            "androidx.core:core:1.15.0",
            "androidx.core:core-ktx:1.15.0",
            "androidx.activity:activity:1.9.3",
            "androidx.activity:activity-ktx:1.9.3",
    )
}

