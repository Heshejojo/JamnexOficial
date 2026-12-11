package com.example.agente_cfe

import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.widget.RemoteViews

class DeviceInfoWidgetProvider : AppWidgetProvider() {
	override fun onUpdate(
		context: Context,
		appWidgetManager: AppWidgetManager,
		appWidgetIds: IntArray,
	) {
		val preferences = context.getSharedPreferences(
			PREFERENCES_NAME,
			Context.MODE_PRIVATE,
		)
		appWidgetIds.forEach { widgetId ->
			val views = RemoteViews(context.packageName, R.layout.device_info_widget).apply {
				setTextViewText(R.id.widget_serial, value(preferences.getString("serial", null)))
				setTextViewText(R.id.widget_imei_1, value(preferences.getString("imei_1", null)))
				setTextViewText(R.id.widget_imei_2, value(preferences.getString("imei_2", null)))
				setTextViewText(R.id.widget_iccid, value(preferences.getString("iccid", null)))
			}
			appWidgetManager.updateAppWidget(widgetId, views)
		}
	}

	companion object {
		private const val PREFERENCES_NAME = "JamnexDeviceIdentity"

		fun update(
			context: Context,
			serial: String?,
			imei1: String?,
			imei2: String?,
			iccids: List<String>,
		) {
			context.getSharedPreferences(PREFERENCES_NAME, Context.MODE_PRIVATE)
				.edit()
				.putString("serial", serial.clean())
				.putString("imei_1", imei1.clean())
				.putString("imei_2", imei2.clean())
				.putString(
					"iccid",
					iccids.mapNotNull { it.clean() }.distinct().joinToString(" · "),
				)
				.apply()

			val manager = AppWidgetManager.getInstance(context)
			val provider = ComponentName(context, DeviceInfoWidgetProvider::class.java)
			val widgetIds = manager.getAppWidgetIds(provider)
			if (widgetIds.isNotEmpty()) {
				DeviceInfoWidgetProvider().onUpdate(context, manager, widgetIds)
			}
		}

		private fun value(value: String?): String =
			value?.takeIf { it.isNotBlank() } ?: "No disponible"

		private fun String?.clean(): String? =
			this?.trim()?.takeIf { it.isNotEmpty() }
	}
}
