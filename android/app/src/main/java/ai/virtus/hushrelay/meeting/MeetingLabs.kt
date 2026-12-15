package ai.virtus.hushrelay.meeting

import android.content.ComponentName
import android.content.Context
import android.content.pm.PackageManager

/** Meetings' Labs switches, both off by default.
 *
 * - Open and import in Meetings: Open meeting file and Import audio or video on the Meetings screen, and Hushrelay listed under
 *   Open with for a `.hushrelaymeeting` file. Off, the Open with entry is a disabled component, so Android never lists it.
 * - Export formats and search in Meetings: Share as Markdown, text, text with timestamps, SRT or WebVTT, and a search field. */
internal object MeetingLabs {
    private const val PREFS = "meeting_labs"
    private const val EXPORT_SEARCH = "export_search"
    private const val OPEN_ALIAS = "ai.virtus.hushrelay.meeting.MeetingOpenAlias"

    private fun alias(context: Context) = ComponentName(context.packageName, OPEN_ALIAS)

    /** Open and import in Meetings is the Open with entry's enabled state, not a preference. */
    fun imports(context: Context): Boolean =
        context.packageManager.getComponentEnabledSetting(alias(context)) == PackageManager.COMPONENT_ENABLED_STATE_ENABLED

    fun setImports(context: Context, on: Boolean) {
        context.packageManager.setComponentEnabledSetting(alias(context),
            if (on) PackageManager.COMPONENT_ENABLED_STATE_ENABLED else PackageManager.COMPONENT_ENABLED_STATE_DEFAULT,
            PackageManager.DONT_KILL_APP)
    }

    fun exportSearch(context: Context): Boolean =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(EXPORT_SEARCH, false)

    fun setExportSearch(context: Context, on: Boolean) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean(EXPORT_SEARCH, on).apply()
    }
}
