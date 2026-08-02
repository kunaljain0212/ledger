package com.kunal.ledger

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.net.Uri
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetProvider

/// Home-screen mic widget. It cannot record; tapping it launches the app at
/// homeWidget://voice, which the Flutter side routes to /voice (auto-records).
class MicWidgetProvider : HomeWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences
    ) {
        appWidgetIds.forEach { id ->
            val views = RemoteViews(context.packageName, R.layout.mic_widget).apply {
                val intent = HomeWidgetLaunchIntent.getActivity(
                    context,
                    MainActivity::class.java,
                    Uri.parse("homeWidget://voice?homeWidget")
                )
                setOnClickPendingIntent(R.id.mic_widget_root, intent)
            }
            appWidgetManager.updateAppWidget(id, views)
        }
    }
}
