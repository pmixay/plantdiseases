package com.plantdiseases.app.testutil

import com.plantdiseases.app.auth.AuthRepository
import com.plantdiseases.app.auth.InstallationIdProvider
import com.plantdiseases.app.auth.PreparedRefresh
import com.plantdiseases.app.auth.RefreshTokenVault
import com.plantdiseases.app.data.account.AuthProvider
import kotlinx.coroutines.runBlocking

/** An account signed in through [api], with its refresh token in memory only. */
fun signedInAuth(api: FakeAccountApi = FakeAccountApi()): AuthRepository =
    AuthRepository(api, MemoryVault(), FixedInstallationId).also {
        runBlocking { it.signIn(AuthProvider.YANDEX, "synthetic-provider-token") }
    }

private class MemoryVault : RefreshTokenVault {
    private var token: String? = null

    override fun read(): String? = token

    override fun prepareRefresh(): PreparedRefresh? =
        token?.let { PreparedRefresh(it, "00000000-0000-4000-8000-000000000010") }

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
