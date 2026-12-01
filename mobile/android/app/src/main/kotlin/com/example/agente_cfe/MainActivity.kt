package com.example.agente_cfe

import android.Manifest
import android.app.usage.NetworkStatsManager
import android.app.ActivityManager
import android.net.ConnectivityManager
import android.content.pm.PackageManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.Uri
import android.provider.Settings
import android.app.AppOpsManager
import android.os.Build
import android.os.BatteryManager
import android.os.Environment
import android.os.Process
import android.os.StatFs
import android.telephony.TelephonyManager
import android.content.pm.ApplicationInfo
import android.telephony.SubscriptionManager
import android.util.Log
import androidx.core.content.FileProvider
import org.json.JSONObject
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.work.Constraints
import androidx.work.ExistingWorkPolicy
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.workDataOf
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.security.MessageDigest
import java.util.concurrent.TimeUnit
import kotlin.math.roundToInt

/**
 * Puente entre Flutter y las APIs Android para permisos, telemetría, SIMs,
 * planificación del trabajo en segundo plano y solicitudes a la API.
 */
class MainActivity : FlutterActivity() {
	// Los nombres de canal deben coincidir con los servicios MethodChannel de Dart.
	private val channelName = "agente_cfe/sim"
	private val apiChannelName = "agente_cfe/api"
	private val permissionRequestCode = 901
	private var usageAccessPromptShown = false
	private var permissionRequestInProgress = false
	private val apiNetworkSessionLock = Any()
	private var apiNetworkSession: ApiNetworkClient.Session? = null

	/** Calcula el SHA-256 del archivo en bloques sin cargar la APK completa a memoria. */
	private fun sha256(file: File): String {
		val digest = MessageDigest.getInstance("SHA-256")
		FileInputStream(file).use { input ->
			val buffer = ByteArray(64 * 1024)
			while (true) {
				val length = input.read(buffer)
				if (length < 0) break
				digest.update(buffer, 0, length)
			}
		}
		return digest.digest().joinToString("") { "%02x".format(it) }
	}

	/** Consulta el permiso especial que habilita estadísticas de uso de red. */
	private fun hasUsageAccess(): Boolean {
		if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return true
		val appOps = getSystemService(Context.APP_OPS_SERVICE) as AppOpsManager
		return appOps.checkOpNoThrow(
			AppOpsManager.OPSTR_GET_USAGE_STATS,
			Process.myUid(),
			packageName,
		) == AppOpsManager.MODE_ALLOWED
	}

	/** Abre una sola vez la pantalla de ajustes si Android exige acceso de uso. */
	private fun requestUsageAccessIfNeeded() {
		if (hasUsageAccess() || usageAccessPromptShown) return
		usageAccessPromptShown = true
		startActivity(Intent(Settings.ACTION_USAGE_ACCESS_SETTINGS))
	}

	/** Enumera permisos runtime necesarios para consultar SIMs e identidad del teléfono. */
	private fun requiredRuntimePermissions(): Array<String> {
		val permissions = mutableListOf<String>()

		if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
			permissions.add(Manifest.permission.ACCESS_COARSE_LOCATION)
			permissions.add(Manifest.permission.ACCESS_FINE_LOCATION)
		}

		permissions.add(Manifest.permission.READ_PHONE_STATE)
		if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
			permissions.add(Manifest.permission.READ_PHONE_NUMBERS)
		}

		return permissions.filter {
			ContextCompat.checkSelfPermission(this, it) != PackageManager.PERMISSION_GRANTED
		}.distinct().toTypedArray()
	}

	/** Solicita permisos faltantes y devuelve si la lectura debe esperar al usuario. */
	private fun requestRequiredPermissionsIfNeeded(): Boolean {
		if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return false
		val missingPermissions = requiredRuntimePermissions()
		if (missingPermissions.isNotEmpty() && !permissionRequestInProgress) {
			permissionRequestInProgress = true
			ActivityCompat.requestPermissions(this, missingPermissions, permissionRequestCode)
		}
		return missingPermissions.isNotEmpty()
	}

	/** Respaldo del número de línea cuando la información de la suscripción está vacía. */
	private fun fallbackPhoneNumber(): String? {
		return runCatching { getSystemService(Context.TELEPHONY_SERVICE).let { it as TelephonyManager }.line1Number }
			.getOrNull()
	}

	/** Normaliza MCC preservando ceros iniciales en Android anterior a Q. */
	private fun subscriptionMcc(subscription: android.telephony.SubscriptionInfo): String? {
		return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
			subscription.mccString
		} else {
			subscription.mcc.takeIf { it > 0 }?.toString()?.padStart(3, '0')
		}
	}

	/** Normaliza MNC para que los campos antiguos y nuevos tengan formato de texto. */
	private fun subscriptionMnc(subscription: android.telephony.SubscriptionInfo): String? {
		return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
			subscription.mncString
		} else {
			subscription.mnc.takeIf { it > 0 }?.toString()
		}
	}

	/** Acepta ICCID con longitud y caracteres esperados y descarta valores incompletos. */
	private fun validIccid(value: String?): String? {
		return value
			?.trim()
			?.takeIf { it.length in 18..22 && it.all(Char::isDigit) }
	}

	/** Prueba fuentes de ICCID por prioridad, ya que cada fabricante expone APIs distintas. */
	private fun subscriptionIccid(
		subscription: android.telephony.SubscriptionInfo,
		telephonyManager: TelephonyManager,
	): String? {
		val direct = runCatching { subscription.iccId }.getOrNull()
		val bySubscription = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
			runCatching {
				telephonyManager
					.createForSubscriptionId(subscription.subscriptionId)
					.simSerialNumber
			}.getOrNull()
		} else {
			null
		}
		val defaultSubscription = runCatching { telephonyManager.simSerialNumber }.getOrNull()
		return validIccid(direct)
			?: validIccid(bySubscription)
			?: validIccid(defaultSubscription)
	}

	/** Busca el número de serie de Android; puede ser inaccesible en versiones recientes. */
	private fun getDeviceSerial(): String? {
		val frameworkSerial = runCatching {
			when {
				Build.VERSION.SDK_INT >= Build.VERSION_CODES.O -> Build.getSerial()
				else -> Build.SERIAL
			}
		}.getOrNull()?.trim()?.takeUnless { it.isBlank() || it.equals("unknown", true) }
		if (frameworkSerial != null) return frameworkSerial

		return runCatching {
			Runtime.getRuntime().exec(arrayOf("getprop", "ro.serialno")).inputStream
				.bufferedReader()
				.use { it.readLine()?.trim() }
		}.getOrNull()?.takeUnless { it.isNullOrBlank() || it.equals("unknown", true) }
	}

	/** Solicita permisos iniciales antes de pedir acceso especial a estadísticas. */
	override fun onCreate(savedInstanceState: android.os.Bundle?) {
		super.onCreate(savedInstanceState)
		if (!requestRequiredPermissionsIfNeeded()) {
			requestUsageAccessIfNeeded()
		}
	}

	/** Registra los canales que permiten a Flutter llamar APIs y servicios nativos. */
	override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
		super.configureFlutterEngine(flutterEngine)
		MethodChannel(flutterEngine.dartExecutor.binaryMessenger, apiChannelName).setMethodCallHandler { call, result ->
			when (call.method) {
				"appVersion" -> {
					try {
						val info = packageManager.getPackageInfo(packageName, 0)
						val versionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
							info.longVersionCode
						} else {
							@Suppress("DEPRECATION")
							info.versionCode.toLong()
						}
						result.success(mapOf(
							"versionCode" to versionCode,
							"versionName" to info.versionName,
						))
					} catch (error: Exception) {
						result.error("app_version_failed", error.message, null)
					}
				}

				// Una sesión fija las redes disponibles para varios POST consecutivos.
				"beginNetworkSession" -> Thread {
					try {
						val session = ApiNetworkClient(applicationContext).openSession()
						synchronized(apiNetworkSessionLock) {
							apiNetworkSession?.close()
							apiNetworkSession = session
						}
						result.success(null)
					} catch (error: Exception) {
						result.error("network_session_failed", error.message, null)
					}
				}.start()

				// Cierra callbacks de red al terminar el lote o ante un error de Dart.
				"endNetworkSession" -> {
					synchronized(apiNetworkSessionLock) {
						apiNetworkSession?.close()
						apiNetworkSession = null
					}
					result.success(null)
				}

				"getJson" -> {
					val baseUrl = call.argument<String>("baseUrl")
					val endpoint = call.argument<String>("endpoint")
					val token = call.argument<String>("token")
					if (baseUrl.isNullOrBlank() || endpoint.isNullOrBlank() || token.isNullOrBlank()) {
						result.error("invalid_api_request", "Faltan datos para la consulta autenticada.", null)
						return@setMethodCallHandler
					}
					Thread {
						try {
							val session = synchronized(apiNetworkSessionLock) { apiNetworkSession }
							val response = if (session != null) {
								session.get(baseUrl, endpoint, token)
							} else {
								ApiNetworkClient(applicationContext).openSession().use {
									it.get(baseUrl, endpoint, token)
								}
							}
							result.success(mapOf("statusCode" to response.first, "body" to response.second))
						} catch (error: Exception) {
							result.error("api_request_failed", error.message, null)
						}
					}.start()
				}

				"downloadApk" -> {
					val baseUrl = call.argument<String>("baseUrl")
					val endpoint = call.argument<String>("endpoint")
					val token = call.argument<String>("token")
					val expectedHash = call.argument<String>("sha256")
					val expectedVersionCode = call.argument<Number>("versionCode")?.toLong()
					if (
						baseUrl.isNullOrBlank() || endpoint.isNullOrBlank() ||
						token.isNullOrBlank() || expectedHash.isNullOrBlank() ||
						expectedVersionCode == null
					) {
						result.error("invalid_apk_download", "Faltan datos para descargar la actualización.", null)
						return@setMethodCallHandler
					}
					Thread {
						try {
							val apk = File(cacheDir, "jamnex-update-$expectedVersionCode.apk")
							if (!apk.exists() || sha256(apk) != expectedHash.lowercase()) {
								apk.delete()
								val session = synchronized(apiNetworkSessionLock) { apiNetworkSession }
								if (session != null) {
									session.download(baseUrl, endpoint, token, apk)
								} else {
									ApiNetworkClient(applicationContext).openSession().use {
										it.download(baseUrl, endpoint, token, apk)
									}
								}
							}
							if (sha256(apk) != expectedHash.lowercase()) {
								apk.delete()
								error("La APK descargada no coincide con su SHA-256.")
							}
							val archive = packageManager.getPackageArchiveInfo(apk.absolutePath, 0)
								?: error("El archivo descargado no es una APK válida.")
							if (archive.packageName != packageName) {
								apk.delete()
								error("La APK pertenece a otra aplicación.")
							}
							val archiveVersionCode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
								archive.longVersionCode
							} else {
								@Suppress("DEPRECATION")
								archive.versionCode.toLong()
							}
							if (archiveVersionCode != expectedVersionCode) {
								apk.delete()
								error("El código de versión de la APK no coincide con la publicación.")
							}
							result.success(mapOf("path" to apk.absolutePath))
						} catch (error: Exception) {
							Log.e("JamnexOTA", "No se pudo descargar o verificar la actualización.", error)
							result.error("apk_download_failed", error.message, null)
						}
					}.start()
				}

				"installApk" -> {
					val path = call.argument<String>("path")
					if (path.isNullOrBlank()) {
						result.error("invalid_apk_path", "No se indicó la APK descargada.", null)
						return@setMethodCallHandler
					}
					try {
						val apk = File(path).canonicalFile
						val cacheDirectory = cacheDir.canonicalFile
						if (!apk.path.startsWith(cacheDirectory.path + File.separator) || !apk.isFile) {
							error("La APK no está dentro del almacenamiento privado de la aplicación.")
						}
						if (
							Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
							!packageManager.canRequestPackageInstalls()
						) {
							startActivity(
								Intent(
									Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
									Uri.parse("package:$packageName"),
								),
							)
							result.success(mapOf("permissionRequired" to true))
							return@setMethodCallHandler
						}
						val apkUri = FileProvider.getUriForFile(
							this,
							"$packageName.fileprovider",
							apk,
						)
						startActivity(
							Intent(Intent.ACTION_INSTALL_PACKAGE).apply {
								setDataAndType(
									apkUri,
									"application/vnd.android.package-archive",
								)
								flags = Intent.FLAG_GRANT_READ_URI_PERMISSION
							},
						)
						result.success(mapOf("permissionRequired" to false))
					} catch (error: Exception) {
						result.error("apk_install_failed", error.message, null)
					}
				}

				// Valida argumentos en el hilo de UI y hace el acceso de red en segundo plano.
				"postJson" -> {
					val baseUrl = call.argument<String>("baseUrl")
					val endpoint = call.argument<String>("endpoint")
					val payload = call.argument<Map<String, Any?>>("payload")
					val token = call.argument<String>("token")
					if (baseUrl.isNullOrBlank() || endpoint.isNullOrBlank() || payload == null) {
						result.error("invalid_api_request", "Faltan datos para la solicitud API.", null)
						return@setMethodCallHandler
					}
					Thread {
						try {
							val session = synchronized(apiNetworkSessionLock) { apiNetworkSession }
							val response = if (session != null) {
								session.post(baseUrl, endpoint, JSONObject(payload), token)
							} else {
								ApiNetworkClient(applicationContext).openSession().use {
									it.post(baseUrl, endpoint, JSONObject(payload), token)
								}
							}
							result.success(mapOf("statusCode" to response.first, "body" to response.second))
						} catch (error: Exception) {
							result.error("api_request_failed", error.message, null)
						}
					}.start()
				}

				else -> result.notImplemented()
			}
		}

		MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName).setMethodCallHandler { call, result ->
			// Este canal expone permisos y telemetría de telefonía al código Flutter.
			if (call.method == "requestPermissions") {
				if (!requestRequiredPermissionsIfNeeded()) {
					requestUsageAccessIfNeeded()
				}
				result.success(null)
				return@setMethodCallHandler
			}

			if (call.method == "scheduleBackgroundSync") {
				// Conserva la URL y registra una tarea periódica, otra al reconectar y un watchdog.
				val baseUrl = call.argument<String>("baseUrl")
				if (baseUrl.isNullOrBlank()) {
					result.error("invalid_base_url", "La URL de la API está vacía.", null)
					return@setMethodCallHandler
				}
				applicationContext
					.getSharedPreferences("JamnexBackgroundSync", Context.MODE_PRIVATE)
					.edit()
					.putString("base_url", baseUrl.trimEnd('/'))
					.apply()
				val request = PeriodicWorkRequestBuilder<JamnexSyncWorker>(
					2,
					TimeUnit.HOURS,
				)
					.setConstraints(
						Constraints.Builder()
							.setRequiredNetworkType(NetworkType.CONNECTED)
							.build(),
					)
					.setInputData(workDataOf("base_url" to baseUrl))
					.build()
				WorkManager.getInstance(applicationContext).enqueueUniquePeriodicWork(
					"jamnex_background_sync",
					ExistingPeriodicWorkPolicy.UPDATE,
					request,
				)
				val reconnectRequest = OneTimeWorkRequestBuilder<JamnexSyncWorker>()
					.setConstraints(
						Constraints.Builder()
							.setRequiredNetworkType(NetworkType.CONNECTED)
							.build(),
					)
					.setInitialDelay(1, TimeUnit.MINUTES)
					.setInputData(workDataOf("base_url" to baseUrl))
					.build()
				WorkManager.getInstance(applicationContext).enqueueUniqueWork(
					"jamnex_reconnect_sync",
					ExistingWorkPolicy.KEEP,
					reconnectRequest,
				)
				val watchdogRequest = OneTimeWorkRequestBuilder<JamnexSyncWorker>()
					.setConstraints(
						Constraints.Builder()
							.setRequiredNetworkType(NetworkType.CONNECTED)
							.build(),
					)
					.setInitialDelay(2, TimeUnit.HOURS)
					.setInputData(
						workDataOf(
							"base_url" to baseUrl,
							"network_watchdog" to true,
						),
					)
					.build()
				WorkManager.getInstance(applicationContext).enqueueUniqueWork(
					"jamnex_network_watchdog",
					ExistingWorkPolicy.KEEP,
					watchdogRequest,
				)
				result.success(null)
				return@setMethodCallHandler
			}

			if (call.method == "getTelemetry") {
				// La recolección nativa se ejecuta fuera del hilo UI para mantener fluida la app.
				if (!requestRequiredPermissionsIfNeeded()) {
					requestUsageAccessIfNeeded()
				}
				Thread {
					try {
						result.success(collectTelemetry())
					} catch (_: Exception) {
						result.success(emptyMap<String, Any?>())
					}
				}.start()
				return@setMethodCallHandler
			}

			if (call.method != "getSimInfo") {
				result.notImplemented()
				return@setMethodCallHandler
			}

			// Distingue falta de permiso de una consulta correcta que devolvió cero SIMs.
			val missingPermissions = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
				requiredRuntimePermissions()
			} else {
				emptyArray()
			}
			if (missingPermissions.isNotEmpty()) {
				requestRequiredPermissionsIfNeeded()
				result.success(mapOf(
					"readable" to false,
					"sims" to emptyList<Map<String, Any?>>(),
				))
				return@setMethodCallHandler
			}

			try {
				val subscriptionManager =
					getSystemService(Context.TELEPHONY_SUBSCRIPTION_SERVICE) as? SubscriptionManager
				// Algunos fabricantes no completan la lista activa; se consulta cada ranura como respaldo.
				var subscriptions = subscriptionManager?.activeSubscriptionInfoList.orEmpty()
				if (subscriptions.isEmpty() && Build.VERSION.SDK_INT >= Build.VERSION_CODES.LOLLIPOP_MR1) {
					val telephonyManager =
						getSystemService(Context.TELEPHONY_SERVICE) as TelephonyManager
					subscriptions = (0 until telephonyManager.phoneCount).mapNotNull { slot ->
						runCatching {
							subscriptionManager?.getActiveSubscriptionInfoForSimSlotIndex(slot)
						}.getOrNull()
					}.distinctBy { it.subscriptionId }
				}
				if (subscriptions.isEmpty()) {
					result.success(
						mapOf(
							"readable" to true,
							"sims" to emptyList<Map<String, Any?>>(),
						),
					)
					return@setMethodCallHandler
				}
				val telephonyManager =
					getSystemService(Context.TELEPHONY_SERVICE) as TelephonyManager
				// Devuelve una forma estable a Flutter, normalizando datos que Android puede ocultar.
				result.success(mapOf("readable" to true, "sims" to subscriptions.map { subscription ->
					mapOf(
						"subscription_id" to subscription.subscriptionId,
						"slot" to subscription.simSlotIndex,
						"operador" to subscription.carrierName?.toString(),
						"pais" to subscription.countryIso,
						"mcc" to subscriptionMcc(subscription),
						"mnc" to subscriptionMnc(subscription),
						"iccid" to subscriptionIccid(subscription, telephonyManager),
						"numero" to (runCatching { subscription.number }.getOrNull() ?: fallbackPhoneNumber()),
						"carrier_id" to if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) subscription.carrierId else null,
						"esim" to if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) subscription.isEmbedded else false,
						"activa" to true,
					)
				}))
			} catch (_: SecurityException) {
				result.success(mapOf(
					"readable" to false,
					"sims" to emptyList<Map<String, Any?>>(),
				))
			}
		}
	}

	/** Reanuda el flujo de permisos especiales tras el diálogo de permisos runtime. */
	override fun onRequestPermissionsResult(
		requestCode: Int,
		permissions: Array<out String>,
		grantResults: IntArray,
	) {
		super.onRequestPermissionsResult(requestCode, permissions, grantResults)
		if (requestCode == permissionRequestCode) {
			permissionRequestInProgress = false
			if (requiredRuntimePermissions().isEmpty()) {
				requestUsageAccessIfNeeded()
			}
		}
	}

	/** Lee métricas de sistema, telephony y aplicaciones visibles para la pantalla Flutter. */
	private fun collectTelemetry(): Map<String, Any?> {
		val activityManager = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
		val telephonyManager = getSystemService(Context.TELEPHONY_SERVICE) as TelephonyManager
		val memory = ActivityManager.MemoryInfo()
		activityManager.getMemoryInfo(memory)
		val storage = StatFs(Environment.getDataDirectory().path)
		val totalStorageBytes = storage.totalBytes.toDouble()
		val availableStorageBytes = storage.availableBytes.toDouble()
		val battery = registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
		val batteryPercent = battery?.let {
			val level = it.getIntExtra(BatteryManager.EXTRA_LEVEL, -1)
			val scale = it.getIntExtra(BatteryManager.EXTRA_SCALE, -1)
			if (level < 0 || scale <= 0) null
			else (level * 100.0 / scale).roundToInt().coerceIn(0, 100)
		}
		val temperature = battery?.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, Int.MIN_VALUE)
			?.takeUnless { it == Int.MIN_VALUE }?.div(10.0)

		return mapOf(
			"device_uuid" to Settings.Secure.getString(
				contentResolver,
				Settings.Secure.ANDROID_ID,
			)?.takeIf { it.isNotBlank() },
			"ram_total_mb" to bytesToMb(memory.totalMem),
			"ram_used_mb" to bytesToMb((memory.totalMem - memory.availMem)),
			"ram_available_mb" to bytesToMb(memory.availMem),
			"storage_total_mb" to bytesToMb(totalStorageBytes),
			"storage_used_mb" to bytesToMb((totalStorageBytes - availableStorageBytes).toLong()),
			"storage_available_mb" to bytesToMb(availableStorageBytes.toLong()),
			"battery_temperature_c" to temperature,
			"battery_percent" to batteryPercent,
			"serial" to getDeviceSerial(),
			"imei_1" to if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) runCatching { telephonyManager.getImei(0) }.getOrNull() else null,
			"imei_2" to if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) runCatching { telephonyManager.getImei(1) }.getOrNull() else null,
			"mobile_data_day_mb" to queryMobileDataUsage(1),
			"mobile_data_sim_slot" to defaultDataSimSlot(),
			"mobile_data_limit_mb" to 2048.0,
			"applications" to visibleApplications(),
			"network_technology" to networkTechnology(telephonyManager),
			"carrier_name" to telephonyManager.networkOperatorName,
			"carrier_id" to if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) telephonyManager.simCarrierId else null,
			"roaming" to runCatching { telephonyManager.isNetworkRoaming }.getOrDefault(false),
		)
	}

	/** Identifica la SIM configurada para los datos móviles, si Android lo permite. */
	private fun defaultDataSimSlot(): Int? = try {
		val manager = getSystemService(SubscriptionManager::class.java)
		val subscriptions = manager?.activeSubscriptionInfoList.orEmpty()
		if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
			val defaultId = SubscriptionManager.getDefaultDataSubscriptionId()
			subscriptions.firstOrNull { it.subscriptionId == defaultId }?.simSlotIndex
		} else {
			subscriptions.singleOrNull()?.simSlotIndex
		}
	} catch (_: SecurityException) {
		null
	}

	/** Convierte memoria o almacenamiento a MB sin redondear hacia arriba. */
	private fun bytesToMb(value: Long): Double {
		return value.toDouble() / (1024.0 * 1024.0)
	}

	/** Misma conversión para valores de capacidad obtenidos como Double. */
	private fun bytesToMb(value: Double): Double {
		return value / (1024.0 * 1024.0)
	}

	/** Consulta el consumo móvil del periodo reciente; permisos o APIs pueden impedirlo. */
	private fun queryMobileDataUsage(days: Int): Double? {
		return try {
			if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) return null
			val manager = getSystemService(Context.NETWORK_STATS_SERVICE) as NetworkStatsManager
			val end = System.currentTimeMillis()
			val startCalendar = java.util.Calendar.getInstance().apply {
				timeInMillis = end
				set(java.util.Calendar.HOUR_OF_DAY, 0)
				set(java.util.Calendar.MINUTE, 0)
				set(java.util.Calendar.SECOND, 0)
				set(java.util.Calendar.MILLISECOND, 0)
				add(java.util.Calendar.DAY_OF_YEAR, -(days - 1))
			}
			val subscriberId = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
				null
			} else {
				(getSystemService(Context.TELEPHONY_SERVICE) as TelephonyManager).subscriberId
			}
			val bucket = manager.querySummaryForDevice(
				ConnectivityManager.TYPE_MOBILE,
				subscriberId,
				startCalendar.timeInMillis,
				end,
			)
			(bucket.rxBytes + bucket.txBytes).toDouble() / (1024.0 * 1024.0)
		} catch (_: Exception) {
			null
		}
	}

	/** Agrupa el tipo de radio activo en generaciones 2G a 5G para la API. */
	private fun networkTechnology(telephonyManager: TelephonyManager): String? {
		return runCatching {
			when (telephonyManager.dataNetworkType) {
				TelephonyManager.NETWORK_TYPE_GPRS,
				TelephonyManager.NETWORK_TYPE_EDGE,
				TelephonyManager.NETWORK_TYPE_CDMA,
				TelephonyManager.NETWORK_TYPE_1xRTT,
				TelephonyManager.NETWORK_TYPE_IDEN -> "2G"
				TelephonyManager.NETWORK_TYPE_UMTS,
				TelephonyManager.NETWORK_TYPE_EVDO_0,
				TelephonyManager.NETWORK_TYPE_EVDO_A,
				TelephonyManager.NETWORK_TYPE_EVDO_B,
				TelephonyManager.NETWORK_TYPE_HSDPA,
				TelephonyManager.NETWORK_TYPE_HSUPA,
				TelephonyManager.NETWORK_TYPE_HSPA,
				TelephonyManager.NETWORK_TYPE_HSPAP -> "3G"
				TelephonyManager.NETWORK_TYPE_LTE -> "4G"
				TelephonyManager.NETWORK_TYPE_NR -> "5G"
				else -> "Desconocida"
			}
		}.getOrNull()
	}

	/** Lista aplicaciones visibles según las reglas de package visibility de Android. */
	private fun visibleApplications(): List<Map<String, Any?>> {
		return packageManager.getInstalledApplications(PackageManager.GET_META_DATA).map { app ->
			val packageInfo = runCatching { packageManager.getPackageInfo(app.packageName, 0) }.getOrNull()
			mapOf(
				"package_name" to app.packageName,
				"name" to app.loadLabel(packageManager).toString(),
				"version" to packageInfo?.versionName,
				"system" to ((app.flags and ApplicationInfo.FLAG_SYSTEM) != 0),
			)
		}
	}
}
