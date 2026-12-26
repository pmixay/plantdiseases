package com.plantdiseases.app.config

import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.BuildConfig
import org.junit.Test

class ReleaseBuildIdentityTest {
    @Test
    fun releaseIsPlantDiseases20WithYandexAndEmailAccountSystemOnProduction() {
        assertThat(BuildConfig.APPLICATION_ID).isEqualTo("com.plantdiseases.app")
        assertThat(BuildConfig.VERSION_CODE).isEqualTo(20)
        assertThat(BuildConfig.VERSION_NAME).isEqualTo("2.0")
        assertThat(BuildConfig.SYNTHETIC_AUTH_ENABLED).isFalse()
        assertThat(BuildConfig.EMAIL_PASSWORD_AUTH_ENABLED).isTrue()
        assertThat(BuildConfig.YANDEX_OAUTH_CONFIGURED).isTrue()
        assertThat(BuildConfig.VK_OAUTH_CONFIGURED).isFalse()
        assertThat(BuildConfig.APP_API_BASE_URL).isEqualTo("https://pdis.arbuz.lol/")
        assertThat(BuildConfig.ACCOUNT_API_BASE_URL).isEqualTo("https://pdis.arbuz.lol/id/")
    }
}
