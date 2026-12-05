plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

// Versão = número do build no GitHub (VERSAO). Chave de assinatura: arquivo alarme.p12 criado no
// build a partir do secret ALARME_KEYSTORE_B64 (nunca fica no repositório). Formato PKCS12.
val versao = (System.getenv("VERSAO") ?: "1").toInt()
val chave = rootProject.file("alarme.p12")

android {
    namespace = "br.com.tremps.alarmegaiolas"
    compileSdk = 34

    defaultConfig {
        applicationId = "br.com.tremps.alarmegaiolas"
        minSdk = 26
        targetSdk = 34
        versionCode = versao
        versionName = "1.$versao"
    }

    signingConfigs {
        create("tremps") {
            storeFile = chave
            storeType = "pkcs12"
            storePassword = System.getenv("ALARME_STORE_PASS")
            keyAlias = "alarme"
            keyPassword = System.getenv("ALARME_STORE_PASS")
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            signingConfig = if (chave.exists()) signingConfigs.getByName("tremps") else signingConfigs.getByName("debug")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = "17"
    }
    lint {
        abortOnError = false
        checkReleaseBuilds = false
    }
}
