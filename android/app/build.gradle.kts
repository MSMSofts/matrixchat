import java.util.Base64
import java.util.Properties
import java.io.FileInputStream

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

if (file("google-services.json").exists()) {
    apply(plugin = "com.google.gms.google-services")
}

dependencies {
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4") // For flutter_local_notifications // Workaround for: https://github.com/MaikuB/flutter_local_notifications/issues/2286
    implementation("androidx.core:core-ktx:1.17.0") // For Android Auto
}


// Workaround for https://pub.dev/packages/unifiedpush#the-build-fails-because-of-duplicate-classes
configurations.all {
    // Use the latest version published: https://central.sonatype.com/artifact/com.google.crypto.tink/tink-android
    val tink = "com.google.crypto.tink:tink-android:1.23.0"
    // You can also use the library declaration catalog
    // val tink = libs.google.tink
    resolutionStrategy {
        force(tink)
        dependencySubstitution {
            substitute(module("com.google.crypto.tink:tink")).using(module(tink))
        }
    }
}


// CI candidates use a separate Android application ID and ephemeral debug
// signing. Production release signing remains unchanged.
val matrixchatCandidate = System.getenv("MATRIXCHAT_CANDIDATE_BUILD") == "true"
val matrixchatSignedPreview = System.getenv("MATRIXCHAT_SIGNED_PREVIEW") == "true"
val matrixchatPrivateLab = System.getenv("MATRIXCHAT_PRIVATE_LAB_BUILD") == "true"
val matrixchatPrivateMixed = System.getenv("MATRIXCHAT_PRIVATE_MIXED_BUILD") == "true"
val matrixchatArm64Only = System.getenv("MATRIXCHAT_ARM64_ONLY") == "true"
require(!matrixchatArm64Only || matrixchatCandidate || matrixchatSignedPreview) { "ARM64 preview flag requires isolated signing" }
require(!matrixchatPrivateMixed || matrixchatPrivateLab) { "Mixed mode requires the Private Lab flag" }
require(!matrixchatPrivateLab || matrixchatCandidate || (matrixchatPrivateMixed && matrixchatSignedPreview)) { "Private Lab requires isolated signing" }
val privateLabDefine = (project.findProperty("dart-defines") as? String).orEmpty().split(",").filter { it.isNotEmpty() }.any {
    String(Base64.getDecoder().decode(it), Charsets.UTF_8) == "MATRIXCHAT_PRIVATE_LAB=true"
}
require(privateLabDefine == matrixchatPrivateLab) { "Private Lab Dart flag and Android identity must match" }
val privateMixedDefine = (project.findProperty("dart-defines") as? String).orEmpty().split(",").filter { it.isNotEmpty() }.any {
    String(Base64.getDecoder().decode(it), Charsets.UTF_8) == "MATRIXCHAT_PRIVATE_MIXED=true"
}
require(privateMixedDefine == matrixchatPrivateMixed) { "Mixed Dart flag and Android identity must match" }
require(!matrixchatCandidate || !matrixchatSignedPreview) { "Select one MatrixChat build identity" }

android {
    namespace = "chat.fluffy.fluffychat"
    // Workaround for https://github.com/juliansteenbakker/flutter_secure_storage/issues/1224
    compileSdk = 37 //flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_11
        targetCompatibility = JavaVersion.VERSION_11
        isCoreLibraryDesugaringEnabled = true
    }

    signingConfigs {
       if (matrixchatSignedPreview) {
            create("matrixchatPreview") {
                fun requiredEnv(name: String): String =
                    System.getenv(name)?.takeIf { it.isNotEmpty() }
                        ?: error("Missing required preview signing configuration: $name")
                storeFile = file(requiredEnv("MATRIXCHAT_PREVIEW_KEYSTORE"))
                require(storeFile?.isFile == true) { "Preview signing key is missing" }
                storePassword = requiredEnv("MATRIXCHAT_PREVIEW_STORE_PASSWORD")
                keyAlias = requiredEnv("MATRIXCHAT_PREVIEW_KEY_ALIAS")
                keyPassword = requiredEnv("MATRIXCHAT_PREVIEW_KEY_PASSWORD")
            }
       }
       create("release") {
            keyAlias = "dummyAlias"
            keyPassword = "dummyPassword"
            storeFile = file("dummy.keystore")
            storePassword = "dummyStorePassword"
        }
    }

    val keystoreProperties = Properties()
    val keystorePropertiesFile = rootProject.file("key.properties")
    if (keystorePropertiesFile.exists()) {
        keystoreProperties.load(FileInputStream(keystorePropertiesFile))
        signingConfigs.getByName("release").apply {
            keyAlias = keystoreProperties["keyAlias"] as String
            keyPassword = keystoreProperties["keyPassword"] as String
            storeFile = keystoreProperties["storeFile"]?.let { file(it) }
            storePassword = keystoreProperties["storePassword"] as String
        }
    }

    defaultConfig {
        applicationId = when {
            matrixchatPrivateMixed && matrixchatSignedPreview -> "com.msmsofts.matrixchat.mixed.preview"
            matrixchatPrivateMixed -> "com.msmsofts.matrixchat.mixed.lab"
            matrixchatPrivateLab -> "com.msmsofts.matrixchat.private.lab"
            matrixchatSignedPreview -> "com.msmsofts.matrixchat.preview"
            matrixchatCandidate -> "com.msmsofts.matrixchat.candidate"
            else -> "chat.fluffy.fluffychat"
        }
        manifestPlaceholders["matrixchatAppLabel"] = when {
            matrixchatPrivateMixed -> "MatrixChat Mixed Preview"
            matrixchatPrivateLab -> "MatrixChat Private Lab"
            else -> "MatrixChat"
        }
        manifestPlaceholders["matrixchatFcmEnabled"] = file("google-services.json").exists().toString()
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        ndk { // Workaround for https://github.com/flutter/flutter/issues/162153#issuecomment-2612443642
            if (matrixchatArm64Only) {
                abiFilters.clear()
                abiFilters += listOf("arm64-v8a")
            } else if (matrixchatCandidate || matrixchatSignedPreview) {
                // Flutter release AOT does not support 32-bit x86. Never ship
                // an ABI with native plugins but no Flutter runtime.
                abiFilters.clear()
                abiFilters += listOf("armeabi-v7a", "arm64-v8a", "x86_64")
            } else {
                abiFilters += listOf("armeabi-v7a", "arm64-v8a", "x86_64", "x86")
            }
        }
    }

    // Some transitive AARs contain additional native architectures.
    // Keep the packaged libraries consistent with the preview target.
    if (matrixchatCandidate || matrixchatSignedPreview) {
        packaging {
            jniLibs {
                excludes += "**/x86/*.so"
                if (matrixchatArm64Only) {
                    excludes += "**/armeabi-v7a/*.so"
                    excludes += "**/x86_64/*.so"
                }
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName(when {
                matrixchatSignedPreview -> "matrixchatPreview"
                matrixchatCandidate -> "debug"
                else -> "release"
            })
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_11
    }
}


flutter {
    source = "../.."
}
