import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// App protection and offline tests need the example installed from Google Play under an app that
// is set up in Play Console: -PexampleAppId=net.wolvy.spike.attest -PexampleVersionCode=N
// -PuploadKeyProps=/path/upload.properties (storeFile, storePassword, keyAlias, keyPassword; kept
// outside the repository) for `flutter build appbundle`. Without them: the usual example, debug-signed.
val uploadProps = (findProperty("uploadKeyProps") as String?)?.let { path ->
    Properties().apply { file(path).inputStream().use { load(it) } }
}

android {
    namespace = "net.wolvy.player.flutter.example"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        // Add this id to the test account's Allowed apps (Settings → Protection).
        applicationId = (findProperty("exampleAppId") as String?) ?: "net.wolvy.player.flutter.example"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = maxOf(flutter.minSdkVersion, 24)
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = (findProperty("exampleVersionCode") as String?)?.toInt() ?: flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (uploadProps != null) create("upload") {
            storeFile = file(uploadProps.getProperty("storeFile"))
            storePassword = uploadProps.getProperty("storePassword")
            keyAlias = uploadProps.getProperty("keyAlias")
            keyPassword = uploadProps.getProperty("keyPassword")
        }
    }

    buildTypes {
        release {
            // Signed with the debug key so `flutter run --release` works (or with the upload key,
            // for a Play internal-testing build).
            signingConfig = signingConfigs.getByName(if (uploadProps != null) "upload" else "debug")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
