package com.plantdiseases.app.util

import com.plantdiseases.app.BuildConfig

/**
 * The `X-App-Version` header the app sends on every app API request
 * (docs/USAGE_METRICS.md section 1): `<versionName>+<versionCode>`, for
 * example `1.9+19`. The server only uses it as a dimension of its anonymous
 * daily totals. It is never sent to the account service.
 */
object AppVersionHeader {
    const val NAME = "X-App-Version"

    val value: String = "${BuildConfig.VERSION_NAME}+${BuildConfig.VERSION_CODE}"
}
