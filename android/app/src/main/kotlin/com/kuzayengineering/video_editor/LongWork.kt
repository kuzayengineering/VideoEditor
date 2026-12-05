package com.kuzayengineering.video_editor

import java.util.concurrent.Executors

/** One thread for long jobs (reversing, editing copies): they run one after
 * another, never side by side (each needs a video decoder and encoder, and
 * the phone has only a few), and never hold up quick work. */
object LongWork {
    val executor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "long-work").apply { priority = Thread.NORM_PRIORITY - 1 }
    }
}
