import java.util.Properties
import java.io.FileInputStream

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Dedicated, stable release signing key (android/key.properties + the .jks it
// points at). Giving the app a fixed signing identity means reinstalling a new
// build never triggers a signature-mismatch uninstall — which is what silently
// wiped the saved login/session on the TV. Falls back to the debug key only
// if key.properties is absent (e.g. a fresh clone that hasn't copied it in),
// so the build still works everywhere.
val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
val hasReleaseKeystore = keystorePropertiesFile.exists()
if (hasReleaseKeystore) {
    keystoreProperties.load(FileInputStream(keystorePropertiesFile))
}

android {
    namespace = "dev.vixeo"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "dev.vixeo"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // Two apps from one codebase. `tv` is the Android TV / Google TV app
    // (dev.vixeo). `mobile` is the phone app: its own id (installs
    // beside the TV app), no leanback launcher entry, and no TV-only display
    // tricks in MainActivity (see BuildConfig.IS_TV). The Dart side picks its
    // UI from `appFlavor`, so `--flavor mobile` is all a build needs; pubspec's
    // `default-flavor: tv` keeps plain `flutter build apk` building the TV app.
    flavorDimensions += "form"
    productFlavors {
        create("tv") {
            dimension = "form"
            buildConfigField("boolean", "IS_TV", "true")
        }
        create("mobile") {
            dimension = "form"
            applicationIdSuffix = ".mobile"
            buildConfigField("boolean", "IS_TV", "false")
        }
    }

    buildFeatures {
        buildConfig = true
    }

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                keyAlias = keystoreProperties["keyAlias"] as String
                keyPassword = keystoreProperties["keyPassword"] as String
                // storeFile is resolved relative to the app module dir.
                storeFile = file(keystoreProperties["storeFile"] as String)
                storePassword = keystoreProperties["storePassword"] as String
            }
        }
    }

    buildTypes {
        release {
            // Use the dedicated release key when present, else the debug key so
            // the build never hard-fails on a machine without key.properties.
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
        // Profile builds (the Flutter plugin creates this type, so it is caught
        // here rather than declared) carry the same key, so a profiling build can
        // be installed over the real app without the signature-mismatch
        // uninstall that wipes the saved login.
        configureEach {
            if (name == "profile" && hasReleaseKeystore) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    // Native ExoPlayer (Media3) for the SurfaceView-backed video PlatformView —
    // the hardware-overlay path that plays smoothly on this weak PowerVR GPU.
    implementation("androidx.media3:media3-exoplayer:1.4.1")
    implementation("androidx.media3:media3-common:1.4.1")
    // SubtitleView only — the caption renderer a bare SurfaceView doesn't have.
    // (We don't use PlayerView; the OSD is Flutter's.)
    implementation("androidx.media3:media3-ui:1.4.1")
}

flutter {
    source = "../.."
}
