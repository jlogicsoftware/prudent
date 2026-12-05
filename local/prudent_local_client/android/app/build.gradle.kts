import java.io.File
import java.io.FileInputStream
import java.security.KeyStore

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// RELEASE SIGNING (ADR-158, jlogicsoftware/prudent#275). A release build is either signed with the
// release keystore the ENVIRONMENT names, or an UNSIGNED probe that was asked for by name. It is never
// signed with the debug key, and nothing here, and nothing tracked, holds a keystore or a password:
//
//   PRUDENT_ANDROID_KEYSTORE            absolute path of the keystore file, OUTSIDE the repository
//   PRUDENT_ANDROID_KEY_ALIAS           the key's alias
//   PRUDENT_ANDROID_KEYSTORE_PASSWORD   the keystore's password
//   PRUDENT_ANDROID_KEY_PASSWORD        the key's password
//   PRUDENT_ANDROID_UNSIGNED_PROBE=1    compile the release code and leave the artefact unsigned, so it
//                                       cannot be installed or uploaded (what CI does)
//
// With neither, any release build fails in `verifyPrudentReleaseSigning`, before the Dart compile, and
// says which variables are missing, never their values. A debug build reads none of this.
// scripts/android_release_signing.py repeats the presence checks for `task build:local:runners:release`
// so that task stops at once; this file is the authority, since `flutter build apk --release` runs
// without that task. `task verify:local-release` fails if this file lets the debug key back in.
fun prudentEnv(name: String): String? = providers.environmentVariable(name).orNull?.takeIf { it.isNotEmpty() }

val prudentSigningVariables = listOf(
    "PRUDENT_ANDROID_KEYSTORE",
    "PRUDENT_ANDROID_KEY_ALIAS",
    "PRUDENT_ANDROID_KEYSTORE_PASSWORD",
    "PRUDENT_ANDROID_KEY_PASSWORD",
)
val prudentUnsignedProbe = "PRUDENT_ANDROID_UNSIGNED_PROBE"

// Why this build cannot be signed or deliberately unsigned; empty when it can. A value is never quoted.
fun prudentReleaseSigningProblems(): List<String> {
    val probe = prudentEnv(prudentUnsignedProbe)
    if (probe != null && probe != "1") return listOf("$prudentUnsignedProbe must be 1 or unset")
    val given = prudentSigningVariables.filter { prudentEnv(it) != null }
    if (probe == "1") {
        return if (given.isEmpty()) emptyList()
        else listOf("$prudentUnsignedProbe=1 asks for an unsigned build and ${given.joinToString()} asks for a signed one; set one or the other")
    }
    if (given.isEmpty()) {
        return listOf(
            "an Android release build needs a release keystore and none is configured. Set " +
                prudentSigningVariables.joinToString() + " (the keystore file must live OUTSIDE the repository), " +
                "or set $prudentUnsignedProbe=1 for a compile-only build that is deliberately left UNSIGNED. " +
                "The debug key is never used for a release build (ADR-158)."
        )
    }
    val missing = prudentSigningVariables - given.toSet()
    if (missing.isNotEmpty()) {
        return listOf("the Android release signing configuration is incomplete; not set: ${missing.joinToString()}")
    }
    val file = File(prudentEnv("PRUDENT_ANDROID_KEYSTORE")!!)
    if (!file.isAbsolute) return listOf("PRUDENT_ANDROID_KEYSTORE must be an absolute path")
    if (!file.isFile) return listOf("PRUDENT_ANDROID_KEYSTORE does not name an existing file")
    val repoRoot = generateSequence(rootDir.canonicalFile) { it.parentFile }.firstOrNull { File(it, ".git").exists() }
    if (repoRoot != null && file.canonicalFile.startsWith(repoRoot)) {
        return listOf("PRUDENT_ANDROID_KEYSTORE points inside the repository ($repoRoot); a release keystore must live outside it")
    }
    return emptyList()
}

val prudentSigningProblems = prudentReleaseSigningProblems()
val prudentSignsRelease = prudentSigningProblems.isEmpty() && prudentEnv(prudentUnsignedProbe) != "1"

// Opening the keystore proves the password and alias are right and that the key is not Android's debug
// key (a debug keystore handed in as a release one is the same defect as the template's debug signing).
// Passwords are read here and never printed.
val verifyPrudentReleaseSigning by tasks.registering {
    group = "verification"
    description = "Fails a release build that has no release keystore (or probe) configured, or whose key is the debug key."
    doLast {
        if (prudentSigningProblems.isNotEmpty()) {
            throw GradleException(prudentSigningProblems.joinToString("\n") { "Android release signing: $it" })
        }
        if (prudentSignsRelease) {
            val keystore = KeyStore.getInstance(KeyStore.getDefaultType())
            try {
                FileInputStream(prudentEnv("PRUDENT_ANDROID_KEYSTORE")!!).use {
                    keystore.load(it, prudentEnv("PRUDENT_ANDROID_KEYSTORE_PASSWORD")!!.toCharArray())
                }
            } catch (e: Exception) {
                throw GradleException("Android release signing: the keystore could not be opened with PRUDENT_ANDROID_KEYSTORE_PASSWORD (${e.javaClass.simpleName})")
            }
            val certificate = keystore.getCertificate(prudentEnv("PRUDENT_ANDROID_KEY_ALIAS")!!)
                ?: throw GradleException("Android release signing: PRUDENT_ANDROID_KEY_ALIAS names no key in the keystore")
            val subject = (certificate as java.security.cert.X509Certificate).subjectX500Principal.name
            if (subject.contains("CN=Android Debug", ignoreCase = true)) {
                throw GradleException("Android release signing: the configured key is Android's debug key; a release build must not use it (ADR-158)")
            }
        }
    }
}

// preReleaseBuild is the first task of every release variant (assemble, bundle, lint), and
// compileFlutterBuildRelease is Flutter's Dart compile for it, which Gradle does not order after
// preReleaseBuild by itself. Both depend on the check, so a release build with no keystore fails before
// the Dart compile and before any artefact exists. The debug and profile variants run neither.
tasks.matching { it.name == "preReleaseBuild" || it.name == "compileFlutterBuildRelease" }.configureEach {
    dependsOn(verifyPrudentReleaseSigning)
}

android {
    namespace = "com.jlogicsoftware.prudent.local"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        // flutter_local_notifications (the reminder scheduler of packages/prudent_ui) schedules with
        // java.time, which older Android releases lack; desugaring supplies it, and the plugin's build
        // fails without it. The same as client/.
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.jlogicsoftware.prudent.local"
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
        if (prudentSignsRelease) {
            create("release") {
                storeFile = File(prudentEnv("PRUDENT_ANDROID_KEYSTORE")!!)
                keyAlias = prudentEnv("PRUDENT_ANDROID_KEY_ALIAS")
                storePassword = prudentEnv("PRUDENT_ANDROID_KEYSTORE_PASSWORD")
                keyPassword = prudentEnv("PRUDENT_ANDROID_KEY_PASSWORD")
            }
        }
    }

    buildTypes {
        release {
            // Signed with the release keystore the environment names, or left UNSIGNED (a probe, or a
            // build that fails in verifyPrudentReleaseSigning). Never the debug key: with no
            // signingConfig the Android plugin writes no signature for a release variant.
            if (prudentSignsRelease) {
                signingConfig = signingConfigs.getByName("release")
            } else if (prudentEnv(prudentUnsignedProbe) == "1") {
                // Marks the probe inside the artefact, as `task build:local:runners:release` marks it by name.
                versionNameSuffix = "-unsigned-probe"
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
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
}

flutter {
    source = "../.."
}
