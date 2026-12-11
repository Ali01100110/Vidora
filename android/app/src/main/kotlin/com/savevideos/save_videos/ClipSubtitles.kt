package com.savevideos.save_videos

import android.content.Context
import android.util.Log
import java.io.File
import java.util.Locale
import java.util.concurrent.TimeUnit

/**
 * Subtitles for a trimmed clip ("Download only part").
 *
 * yt-dlp cuts the video but always fetches the subtitles for the whole video, so
 * every line would show up at the wrong moment. For clips, the app asks yt-dlp for
 * a plain .srt file instead of embedding it; this shifts each line back by the
 * clip's start, drops lines outside the clip, and adds the track to the video
 * with the bundled ffmpeg (streams are copied, nothing is re-encoded).
 */
object ClipSubtitles {
    private const val TAG = "SaveVideos"

    /** "*20-40" -> (20.0, 40.0) */
    fun parseSection(section: String): Pair<Double, Double>? {
        val m = Regex("""\*?(\d+(?:\.\d+)?)-(\d+(?:\.\d+)?)""").matchEntire(section.trim()) ?: return null
        return m.groupValues[1].toDouble() to m.groupValues[2].toDouble()
    }

    private val timeRe = Regex("""(\d+):(\d{2}):(\d{2})[,.](\d{1,3})""")

    private fun toSec(m: MatchResult): Double {
        val (h, mi, s, ms) = m.destructured
        return h.toInt() * 3600 + mi.toInt() * 60 + s.toInt() + ms.padEnd(3, '0').toInt() / 1000.0
    }

    private fun fmt(t: Double): String {
        val ms = Math.round(t * 1000)
        return String.format(Locale.US, "%02d:%02d:%02d,%03d", ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    }

    /** Moves every line [start] seconds earlier and keeps only what falls inside the clip. */
    fun shiftSrt(srt: String, start: Double, length: Double): String {
        val out = StringBuilder()
        var n = 0
        for (block in srt.replace("\r\n", "\n").split(Regex("\n\\s*\n"))) {
            val lines = block.trim('\n').lines()
            val i = lines.indexOfFirst { it.contains("-->") }
            if (i < 0) continue
            val times = timeRe.findAll(lines[i]).toList()
            if (times.size < 2) continue
            val a = toSec(times[0]) - start
            val b = toSec(times[1]) - start
            if (b <= 0.05 || a >= length) continue
            val text = lines.drop(i + 1).joinToString("\n").trim()
            if (text.isEmpty()) continue
            n++
            out.append(n).append('\n')
                .append(fmt(a.coerceAtLeast(0.0))).append(" --> ").append(fmt(b.coerceAtMost(length))).append('\n')
                .append(text).append("\n\n")
        }
        return out.toString()
    }

    /** "en" / "pt-BR" / "en-orig" -> "eng" / "por" (MP4 language tags are 3 letters). */
    private fun iso3(code: String): String = try {
        Locale(code.substringBefore('-').substringBefore('_')).isO3Language.ifEmpty { "und" }
    } catch (e: Exception) {
        "und"
    }

    /**
     * Adds the shifted subtitles from [dir] to [video]. Returns the new file, or
     * [video] unchanged when there is nothing to add or ffmpeg fails: the clip
     * itself is never lost over its subtitles.
     */
    fun embed(ctx: Context, video: File, dir: File, section: String, lang: String): File {
        try {
            val (start, end) = parseSection(section) ?: return video
            val srt = dir.listFiles()?.firstOrNull { it.extension.equals("srt", true) } ?: run {
                Log.i(TAG, "clip subtitles: no .srt was downloaded"); return video
            }
            val shifted = shiftSrt(srt.readText(), start, end - start)
            if (shifted.isBlank()) {
                Log.i(TAG, "clip subtitles: no lines inside $section"); return video
            }
            val subFile = File(dir, "clip-subs.srt").apply { writeText(shifted) }
            val out = File(dir, "with-subs." + video.extension)
            val base = File(ctx.noBackupFilesDir, "youtubedl-android/packages")
            val ffmpeg = File(ctx.applicationInfo.nativeLibraryDir, "libffmpeg.so")
            val cmd = listOf(
                ffmpeg.absolutePath, "-y", "-v", "error",
                "-i", video.absolutePath, "-i", subFile.absolutePath,
                "-map", "0", "-map", "-0:s", "-map", "1:0",
                "-c", "copy", "-c:s", "mov_text",
                "-metadata:s:s:0", "language=${iso3(lang)}",
                "-movflags", "+faststart",
                out.absolutePath,
            )
            val p = ProcessBuilder(cmd).redirectErrorStream(true).apply {
                environment()["LD_LIBRARY_PATH"] =
                    listOf("python", "ffmpeg", "aria2c").joinToString(":") { File(base, "$it/usr/lib").absolutePath }
            }.start()
            val log = p.inputStream.bufferedReader().readText()
            if (!p.waitFor(120, TimeUnit.SECONDS)) { p.destroy(); throw IllegalStateException("ffmpeg timed out") }
            if (p.exitValue() != 0 || !out.exists() || out.length() == 0L) {
                throw IllegalStateException("ffmpeg exit ${p.exitValue()}: ${log.take(300)}")
            }
            Log.i(TAG, "clip subtitles: added ${shifted.lines().count { it.contains("-->") }} lines ($lang)")
            // Keep the original name: it becomes the file's name in the gallery.
            val named = File(dir, video.name)
            video.delete()
            out.renameTo(named)
            return named
        } catch (e: Exception) {
            Log.w(TAG, "clip subtitles failed, saving the clip without them", e)
            return video
        }
    }
}
