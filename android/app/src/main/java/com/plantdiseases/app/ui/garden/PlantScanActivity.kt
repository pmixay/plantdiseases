package com.plantdiseases.app.ui.garden

import android.content.Context
import android.content.Intent
import android.os.Bundle
import androidx.appcompat.app.AppCompatActivity
import androidx.core.view.WindowCompat
import com.plantdiseases.app.data.local.PlantEntity
import com.plantdiseases.app.ui.camera.CameraFragment
import com.plantdiseases.app.util.LocaleHelper
import dagger.hilt.android.AndroidEntryPoint

/** Keep the attachment target scoped to this camera, never the main Scan tab. */
@AndroidEntryPoint
class PlantScanActivity : AppCompatActivity() {
    override fun attachBaseContext(newBase: Context) {
        super.attachBaseContext(LocaleHelper.applyLocale(newBase))
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        if (savedInstanceState == null) {
            val camera = CameraFragment().apply { arguments = intent.extras }
            supportFragmentManager.beginTransaction().replace(android.R.id.content, camera).commit()
        }
    }

    companion object {
        fun intent(context: Context, plant: PlantEntity): Intent =
            Intent(context, PlantScanActivity::class.java)
                .putExtra(CameraFragment.ARG_PLANT_ID, plant.id)
                .putExtra(CameraFragment.ARG_PLANT_NAME, plant.name)
    }
}
