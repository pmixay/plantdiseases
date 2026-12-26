package com.plantdiseases.app.testutil

import android.content.Context
import com.plantdiseases.app.data.repository.ScanRepository
import dagger.hilt.EntryPoint
import dagger.hilt.InstallIn
import dagger.hilt.android.EntryPointAccessors
import dagger.hilt.components.SingletonComponent

@EntryPoint
@InstallIn(SingletonComponent::class)
interface ScanTestEntryPoint {
    fun scanRepository(): ScanRepository
}

fun testScans(context: Context): ScanRepository =
    EntryPointAccessors.fromApplication(context, ScanTestEntryPoint::class.java).scanRepository()
