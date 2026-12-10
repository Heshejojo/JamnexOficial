package com.example.agente_cfe

import android.content.Intent
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService

class DeviceInfoTileService : TileService() {
	override fun onStartListening() {
		super.onStartListening()
		qsTile?.apply {
			label = "Jamnex"
			state = Tile.STATE_ACTIVE
			if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
				subtitle = "Ficha del equipo"
			}
			if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
				contentDescription = "Abrir serie, IMEI e ICCID del equipo"
			}
			updateTile()
		}
	}

	override fun onClick() {
		super.onClick()
		val intent = Intent(this, MainActivity::class.java).apply {
			action = "com.example.agente_cfe.OPEN_DEVICE_INFO"
			addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
		}
		startActivityAndCollapse(intent)
	}
}
