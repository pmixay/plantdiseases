package com.plantdiseases.app.util.live

/**
 * Every number the live scan is tuned by. The iPhone keeps the same names and values in
 * LiveTuning.swift, and a test there reads this file: keep one plain constant per line.
 * All values are provisional until the test on real phones.
 */
internal object LiveTuning {
    /** This many judgeable leaves in two updates within the window switch to a sample of the plant. */
    const val DENSE_LEAVES = 9
    const val DENSE_WINDOW_MS = 3_000L

    /** Leaves wanted from a dense plant: as many as one request may carry. */
    const val SAMPLE_SIZE = 8

    /** Without a credited leaf, sample mode goes back at or below this many visible leaves. */
    const val DENSE_EXIT = 6

    /** In 2D at most two leaves are credited per window, so one spot cannot fill the sample. */
    const val SAMPLE_SPACING_MS = 1_500L

    /** Accepted looks, and the time since the first one, that settle a leaf without a firm verdict. */
    const val SETTLE_LOOKS = 3
    const val SETTLE_MS = 700L

    /** The same for a suspicious leaf. */
    const val FLAG_LOOKS = 5
    const val FLAG_MS = 1_500L

    /** Failed looks over at least this long, without one accepted, give up on a leaf. */
    const val SKIP_ATTEMPTS = 4
    const val SKIP_MS = 2_500L

    /** After a failed look other leaves go first for this long. */
    const val LOOK_RETRY_MS = 600L

    /** Looks per update on the CPU and on an accelerated detector. */
    const val INSPECTIONS = 2
    const val INSPECTIONS_FAST = 3

    /** Two views are independent from this angle between their directions, or this change of distance. */
    const val VIEW_DEGREES = 15f
    const val VIEW_DISTANCE = 0.25f

    /** Nothing new for this long confirms a reached goal, so leaves that come into view one after another count. */
    const val COVERED_QUIET_MS = 1_500L

    /** Nothing new for this long ends the pass, once enough leaves have photos and it ran long enough. */
    const val IDLE_FINISH_MS = 4_000L
    const val MIN_PHOTOS = 3
    const val MIN_SCAN_MS = 6_000L

    /** Since the first photo. Then the pass ends with what it has. */
    const val MAX_SCAN_MS = 25_000L

    /** A gap between updates counts as at most this much scanning, so a pause cannot end the pass. */
    const val MAX_STEP_MS = 1_000L

    /** Automatic zoom: leaves too small for the wait take one step in, at most so many changes per pass. */
    const val ZOOM_STEP = 1.4f
    const val ZOOM_MAX = 2.5f
    const val ZOOM_WAIT_MS = 1_200L
    const val ZOOM_CHANGES = 4

    /** One step back: leaves lost for this long after a step, or a box above this share of a frame side. */
    const val ZOOM_LOST_MS = 1_500L
    const val ZOOM_LARGE = 0.85f

    /** Distinct azimuth sectors, of 12, that make an AR walk enough. */
    const val AR_MIN_ANGLES = 3
    const val ANCHOR_RETRY_MS = 500L

    /** Upload long side, a leaf's least short side in camera pixels, and where size stops helping its rank. */
    const val PHOTO_MAX_SIDE = 1024
    const val PHOTO_MIN_SIDE = 160
    const val PHOTO_GOOD_SIDE = 448

    /** Where size stops adding weight to a vote. */
    const val VOTE_GOOD_SIDE = 320

    /** A hint stays this long, unless the next one is about light. */
    const val HINT_MS = 900L
}
