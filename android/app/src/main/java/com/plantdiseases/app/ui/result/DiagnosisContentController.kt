package com.plantdiseases.app.ui.result

import android.view.View
import androidx.appcompat.app.AppCompatActivity
import androidx.lifecycle.lifecycleScope
import com.plantdiseases.app.data.local.ScanEntity
import com.plantdiseases.app.data.repository.PlantRepository
import com.plantdiseases.app.data.repository.ScanRepository
import com.plantdiseases.app.databinding.ActivityResultBinding
import com.plantdiseases.app.util.Haptics
import com.plantdiseases.app.util.LocaleHelper
import kotlinx.coroutines.launch

/**
 * Renders the static diagnosis body: the pipeline-warning banner, the
 * alternative-diagnoses bars and the AI plant doctor follow-up. Pure view
 * binding off a [ScanEntity] — no community or feedback state lives here.
 */
class DiagnosisContentController(
    private val activity: AppCompatActivity,
    private val binding: ActivityResultBinding,
    private val plantRepository: PlantRepository,
) {

    fun bindPipelineWarnings(scan: ScanEntity, repository: ScanRepository) {
        if (repository.isAbstainedScan(scan)) {
            binding.cardPipelineWarning.visibility = View.GONE
            return
        }
        // Confidence is part of the status card (and owns its Retry action).
        // Keep only messages that add distinct, actionable context so the
        // result does not become a warning stack.
        val warning = pipelineWarning(
            activity,
            repository.parseWarnings(scan.warnings),
            LocaleHelper.isRussian(activity),
        )
        binding.cardPipelineWarning.visibility = if (warning != null) View.VISIBLE else View.GONE
        if (warning != null) {
            binding.tvPipelineWarningTitle.text = warning.first
            binding.tvPipelineWarningBody.text = warning.second
        }
    }

    fun bindAlternatives(scan: ScanEntity, repository: ScanRepository, isRu: Boolean) {
        if (repository.isAbstainedScan(scan)) {
            binding.cardAlternatives.visibility = View.GONE
            return
        }
        val shown = binding.alternativesLayout.showAlternatives(repository.parseAllProbs(scan.allProbs), isRu)
        binding.cardAlternatives.visibility = if (shown) View.VISIBLE else View.GONE
    }

    /** Wires the doctor action independently of the removed tabs card. */
    fun setupAskDoctor(scan: ScanEntity, repository: ScanRepository) {
        if (repository.isAbstainedScan(scan)) {
            binding.btnAskDoctor.visibility = View.GONE
            return
        }
        // AI Plant Doctor follow-up — the same assistant as the Garden plant
        // detail. If this scan is already attached to a garden plant we open a
        // persistent plant session; otherwise an ephemeral scan session that
        // still carries the diagnosis context.
        binding.btnAskDoctor.setOnClickListener {
            Haptics.tick(activity)
            activity.lifecycleScope.launch {
                val plant = scan.plantId?.let { plantRepository.getPlant(it) }
                if (plant != null) {
                    com.plantdiseases.app.ui.garden.DoctorChatSheet.show(activity.supportFragmentManager, plant)
                } else {
                    com.plantdiseases.app.ui.garden.DoctorChatSheet.show(activity.supportFragmentManager, scan)
                }
            }
        }
    }
}
