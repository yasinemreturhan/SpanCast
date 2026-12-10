import java.io.File
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing: SpanCast is always signed with the same key so updates
// install over each other. key.properties is looked up in android/ first and
// then in ~/.android-keys/spancast/ (backup location). Both are git-ignored.
val releaseKeyProps: Properties? = listOf(
    rootProject.file("key.properties"),
    File(System.getProperty("user.home"), ".android-keys/spancast/key.properties"),
).firstOrNull { it.exists() }?.let { file ->
    Properties().apply {
        file.inputStream().use { load(it) }
        // storeFile is relative to the key.properties location
        val store = File(getProperty("storeFile"))
        setProperty("storeFile", (if (store.isAbsolute) store else File(file.parentFile, store.path)).absolutePath)
    }
}


android {
    namespace = "app.doscreen.doscreen"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "app.doscreen.doscreen"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (releaseKeyProps != null) {
            create("release") {
                storeFile = file(releaseKeyProps.getProperty("storeFile"))
                storePassword = releaseKeyProps.getProperty("storePassword")
                keyAlias = releaseKeyProps.getProperty("keyAlias")
                keyPassword = releaseKeyProps.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release")
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }

    packaging {
        resources {
            excludes += "META-INF/versions/9/OSGI-INF/**"
            excludes += "META-INF/NOTICE.md"
            excludes += "META-INF/LICENSE.md"
        }
    }
}

dependencies {
    implementation("org.bouncycastle:bcprov-jdk18on:1.78.1")
    implementation("com.googlecode.plist:dd-plist:1.28")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.8.1")
    // Same libwebrtc as flutter_webrtc (needed to compile SystemAudioCapture).
    compileOnly("io.github.webrtc-sdk:android:150.7871.01")
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

// No silent fallback to the debug key for release builds: a differently signed
// APK cannot update existing installs. Debug builds (CI) are not affected.
gradle.taskGraph.whenReady {
    val wantsRelease = allTasks.any { it.project == project && it.name.contains("Release") && (it.name.startsWith("assemble") || it.name.startsWith("bundle") || it.name.startsWith("package")) }
    if (wantsRelease && releaseKeyProps == null) {
        throw GradleException("Release key not found: put key.properties in android/ or ~/.android-keys/spancast/")
    }
}
