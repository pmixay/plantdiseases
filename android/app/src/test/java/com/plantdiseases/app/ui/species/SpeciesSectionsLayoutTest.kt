package com.plantdiseases.app.ui.species

import android.app.Application
import android.view.LayoutInflater
import android.view.View
import android.view.ViewGroup
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import androidx.appcompat.app.AppCompatActivity
import com.google.common.truth.Truth.assertThat
import com.google.common.truth.Truth.assertWithMessage
import com.plantdiseases.app.R
import com.plantdiseases.app.ui.common.ExpandableSectionAnimator
import com.plantdiseases.app.ui.common.FactTextBlock
import com.plantdiseases.app.ui.common.factRow
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * Structural contract for the species screen's collapsible sections.
 *
 * SpeciesDetailActivity is `@AndroidEntryPoint`, and there is no Hilt test
 * runner in this module, so this inflates the layout directly instead of
 * launching the Activity. That still covers what hand-editing this 1000-line
 * layout actually breaks: a header or body landing outside its own card, a
 * duplicated id, or a body that does not start collapsed.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [33], application = Application::class)
class SpeciesSectionsLayoutTest {

    private data class SectionIds(
        val name: String,
        val card: Int,
        val header: Int,
        val chevron: Int,
        val body: Int,
    )

    private val sections = listOf(
        // Care is deliberately absent: it has no section card at all — see
        // the care_slot check in the test below.
        SectionIds("about", R.id.card_about, R.id.about_header, R.id.iv_about_chevron, R.id.about_body),
        SectionIds(
            "fertiliser",
            R.id.card_fertiliser,
            R.id.fertiliser_header,
            R.id.iv_fertiliser_chevron,
            R.id.fertiliser_body,
        ),
        SectionIds(
            "diseases",
            R.id.card_diseases,
            R.id.diseases_header,
            R.id.iv_diseases_section_chevron,
            R.id.diseases_body,
        ),
        SectionIds(
            "flowering",
            R.id.card_flowering,
            R.id.flowering_header,
            R.id.iv_flowering_chevron,
            R.id.flowering_body,
        ),
        SectionIds(
            "nativeRange",
            R.id.card_native_range,
            R.id.native_range_header,
            R.id.iv_native_range_chevron,
            R.id.native_range_body,
        ),
        SectionIds("lunar", R.id.card_lunar, R.id.lunar_header, R.id.iv_lunar_chevron, R.id.lunar_body),
    )

    private fun inflate(): View {
        val activity = Robolectric.buildActivity(AppCompatActivity::class.java).setup().get()
        return LayoutInflater.from(activity).inflate(R.layout.activity_species_detail, null)
    }

    private fun View.isDescendantOf(ancestor: View): Boolean {
        var p = parent
        while (p is View) {
            if (p === ancestor) return true
            p = p.parent
        }
        return false
    }

    /**
     * Every structural promise the screen's collapsible sections make, checked
     * on ONE inflation: the layout is by far the largest in the app, and each
     * of these used to launch an activity and inflate it again to read a
     * different facet of the same tree. The animator runs last because it is
     * the only step that mutates the views.
     */
    @Test
    fun sectionsAreSelfContainedCollapsedTappableCardsTheAnimatorCanToggle() {
        val root = inflate()
        val minPx = root.resources.getDimensionPixelSize(R.dimen.species_info_touch_target)
        // Care has no section card at all. CarePlanCardView is already a
        // collapsible card with its own header and chevron, so wrapping it in
        // one stacked two chevrons over a single body and shipped both closed —
        // loadCare() drops it straight into this slot instead.
        val careSlot = root.findViewById<View>(R.id.care_slot)
        assertThat(careSlot).isNotNull()

        for (s in sections) {
            val card = root.findViewById<ViewGroup>(s.card)
            val header = root.findViewById<View>(s.header)
            val chevron = root.findViewById<ImageView>(s.chevron)
            val body = root.findViewById<View>(s.body)
            assertWithMessage("${s.name}: card missing")
                .that(card).isNotNull()
            assertWithMessage("${s.name}: header missing")
                .that(header).isNotNull()
            assertWithMessage("${s.name}: chevron missing")
                .that(chevron).isNotNull()
            assertWithMessage("${s.name}: body missing")
                .that(body).isNotNull()
            // The animator walks up from the card, and toggles the body's
            // visibility — both only behave if they live inside that card.
            assertThat(header.isDescendantOf(card)).isTrue()
            assertThat(chevron.isDescendantOf(card)).isTrue()
            assertThat(body.isDescendantOf(card)).isTrue()

            assertWithMessage("${s.name}: header not clickable")
                .that(header.isClickable).isTrue()
            val declared = header.minimumHeight.coerceAtLeast(header.layoutParams?.height ?: 0)
            assertWithMessage("${s.name}: header below the touch target")
                .that(declared)
                .isAtLeast(minPx)

            assertWithMessage("${s.name}: body should start GONE")
                .that(body.visibility).isEqualTo(View.GONE)
            assertWithMessage("care_slot must not live inside the ${s.name} section")
                .that(careSlot.isDescendantOf(body)).isFalse()

            ExpandableSectionAnimator.update(card, expanded = true, chevron = chevron, animate = false) {
                body.visibility = View.VISIBLE
            }
            assertWithMessage("${s.name}: not expanded")
                .that(body.visibility).isEqualTo(View.VISIBLE)
            assertThat(chevron.rotation).isEqualTo(180f)

            ExpandableSectionAnimator.update(card, expanded = false, chevron = chevron, animate = false) {
                body.visibility = View.GONE
            }
            assertWithMessage("${s.name}: not collapsed")
                .that(body.visibility).isEqualTo(View.GONE)
            assertThat(chevron.rotation).isEqualTo(0f)
        }
    }

    /** The row is the icon, then one text block holding label and value. The
     *  block, not the caller, decides whether the value shares the label's line,
     *  so a short RU label or value can never be split by weights again. */
    @Test
    fun factRowIsIconThenOneTextBlock() {
        val activity = Robolectric.buildActivity(AppCompatActivity::class.java).setup().get()
        val row = activity.factRow(R.drawable.ic_guide, GROUP_LABEL, GROUP_VALUE) as ViewGroup

        assertThat(row.childCount).isEqualTo(2)
        val block = row.getChildAt(1) as FactTextBlock
        assertWithMessage("the block takes the width the icon leaves")
            .that((block.layoutParams as LinearLayout.LayoutParams).width).isEqualTo(0)
        assertThat((block.getChildAt(0) as TextView).text.toString()).isEqualTo(GROUP_LABEL)
        assertThat((block.getChildAt(1) as TextView).text.toString()).isEqualTo(GROUP_VALUE)
    }

    /** Regression: "декоративно-лиственных" was under the old 24-character
     *  inline limit, so it shared a line it did not fit and broke mid-word next
     *  to a two-line label. The choice is now made from measured widths: room
     *  for both keeps one line, too little stacks the value under the label at
     *  full width. Robolectric's text metrics are not real glyph widths, so the
     *  test uses widths far on either side of any plausible text width. */
    @Test
    fun factTextBlockStacksOnlyWhenBothDoNotFit() {
        val activity = Robolectric.buildActivity(AppCompatActivity::class.java).setup().get()
        val row = activity.factRow(R.drawable.ic_guide, GROUP_LABEL, GROUP_VALUE) as ViewGroup
        val block = row.getChildAt(1) as FactTextBlock
        val height = View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED)

        block.measure(View.MeasureSpec.makeMeasureSpec(100_000, View.MeasureSpec.EXACTLY), height)
        assertThat(block.oneLine).isTrue()
        assertThat(block.orientation).isEqualTo(LinearLayout.HORIZONTAL)

        block.measure(View.MeasureSpec.makeMeasureSpec(1, View.MeasureSpec.EXACTLY), height)
        assertThat(block.oneLine).isFalse()
        assertThat(block.orientation).isEqualTo(LinearLayout.VERTICAL)
        val value = block.getChildAt(1).layoutParams as LinearLayout.LayoutParams
        assertWithMessage("a stacked value runs the full width, so no word is split")
            .that(value.width).isEqualTo(ViewGroup.LayoutParams.MATCH_PARENT)
    }

    private companion object {
        const val GROUP_LABEL = "Группа растений"
        const val GROUP_VALUE = "декоративно-лиственных"
    }
}
