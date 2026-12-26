import java.util.Properties
import org.jetbrains.kotlin.gradle.dsl.JvmTarget

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.compose)
    alias(libs.plugins.kotlin.serialization)
}

// A separate ID isolates local testing from the original companion and its signing key.
val alternateId = providers.gradleProperty("agentMeterApplicationId").orNull
require(alternateId == null || alternateId.matches(Regex("[a-zA-Z][a-zA-Z0-9_]*(\\.[a-zA-Z][a-zA-Z0-9_]*)+"))) {
    "Choose a valid Android application ID"
}
val creds = if (alternateId == null) "ai-pocket-android.properties" else "agentmeter-$alternateId.properties"
val demoAssets = tasks.register<Sync>("copyDemoFeed") {
    from(rootProject.file("../sample.json"))
    into(layout.buildDirectory.dir("generated/agentmeterDemo"))
}
tasks.named("preBuild").configure { dependsOn(demoAssets) }

// The signing key stays outside the repository; without it, release builds are simply unsigned.
val signing = File(System.getProperty("user.home"), ".config/$creds")
    .takeIf { it.exists() }?.let { f -> Properties().apply { f.inputStream().use(::load) } }

android {
    namespace = "biz.collver.aipocket"
    sourceSets.getByName("main").assets.srcDir(layout.buildDirectory.dir("generated/agentmeterDemo").get().asFile)
    compileSdk = 37
    buildToolsVersion = "36.0.0"

    defaultConfig {
        applicationId = alternateId ?: "biz.collver.aipocket"
        minSdk = 29
        targetSdk = 37
        versionCode = providers.gradleProperty("agentMeterBuild").orNull?.toInt() ?: 1
        versionName = "1.0"
    }

    signingConfigs {
        signing?.let {
            create("release") {
                storeFile = File(it.getProperty("storeFile"))
                storePassword = it.getProperty("password")
                keyAlias = it.getProperty("alias")
                keyPassword = it.getProperty("password")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release")
            isMinifyEnabled = false
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    buildFeatures {
        compose = true
    }
}

kotlin {
    compilerOptions {
        jvmTarget.set(JvmTarget.JVM_17)
    }
}

dependencies {
    val composeBom = platform(libs.androidx.compose.bom)
    implementation(composeBom)

    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.ui.graphics)
    implementation(libs.androidx.compose.ui.tooling.preview)
    implementation(libs.androidx.compose.foundation)
    implementation(libs.androidx.compose.material3)
    debugImplementation(libs.androidx.compose.ui.tooling)

    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.lifecycle.runtime.ktx)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.lifecycle.viewmodel.ktx)
    implementation(libs.androidx.lifecycle.viewmodel.compose)
    implementation(libs.androidx.glance.appwidget)
    implementation(libs.androidx.work.runtime.ktx)
    implementation(libs.kotlinx.serialization.json)

    testImplementation(libs.junit)
}
