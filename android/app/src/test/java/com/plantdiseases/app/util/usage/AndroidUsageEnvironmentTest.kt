package com.plantdiseases.app.util.usage

import android.app.Application
import android.content.Context
import androidx.test.core.app.ApplicationProvider
import com.google.common.truth.Truth.assertThat
import com.plantdiseases.app.BuildConfig
import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.auth.InstallationIdProvider
import com.plantdiseases.app.auth.PreparedRefresh
import com.plantdiseases.app.auth.RefreshTokenVault
import com.plantdiseases.app.data.account.AuthProvider
import com.plantdiseases.app.testutil.FakeAccountApi
import kotlinx.coroutines.runBlocking
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class AndroidUsageEnvironmentTest {

    private val context: Context = ApplicationProvider.getApplicationContext()

    @Test
    fun guestInputsCarryOnlyCoarseDimensions() = runBlocking<Unit> {
        val auth = AuthRepository(FakeAccountApi(), EmptyVault(), FixedInstallationId)
        auth.restore()

        val inputs = AndroidUsageEnvironment(context, auth).inputs()

        assertThat(inputs.appVersion).isEqualTo(BuildConfig.VERSION_NAME)
        assertThat(inputs.appBuild).isEqualTo(BuildConfig.VERSION_CODE)
        assertThat(inputs.androidApi).isEqualTo(33)
        assertThat(inputs.signedIn).isFalse()
        assertThat(inputs.locale).isAnyOf("en", "ru", "other")
        assertThat(inputs.installTimes).isNotNull()
    }

    @Test
    fun signedInIsABooleanFromTheAuthState() = runBlocking<Unit> {
        val auth = AuthRepository(FakeAccountApi(), EmptyVault(), FixedInstallationId)
        auth.signIn(AuthProvider.YANDEX, "synthetic-provider-token")

        assertThat(AndroidUsageEnvironment(context, auth).inputs().signedIn).isTrue()
    }

    @Test
    fun stateSurvivesInItsOwnPreferencesFile() {
        val first = UsageStatsStore(SharedPreferencesUsageStateStorage(context))
        first.recordAquaScan("healthy", abstained = false)
        first.recordAppStart()

        val reopened = UsageStatsStore(SharedPreferencesUsageStateStorage(context))

        assertThat(reopened.snapshot().activeDays).containsExactly(reopened.today().toString())
        assertThat(reopened.snapshot().aquaDays.getValue(reopened.today().toString()).classes)
            .containsExactly("healthy", 1)
        assertThat(context.getSharedPreferences("usage_stats_v1", Context.MODE_PRIVATE).all).hasSize(1)
    }

    private class EmptyVault : RefreshTokenVault {
        private var token: String? = null

        override fun read(): String? = token

        override fun prepareRefresh(): PreparedRefresh? = null

        override fun write(token: String) {
            this.token = token
        }

        override fun clear() {
            token = null
        }
    }

    private object FixedInstallationId : InstallationIdProvider {
        override fun get(): String = "00000000-0000-4000-8000-000000000099"

        override fun rotate() = Unit
    }
}
