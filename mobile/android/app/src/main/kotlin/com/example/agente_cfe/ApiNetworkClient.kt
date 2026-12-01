package com.example.agente_cfe

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.util.Log
import org.json.JSONObject
import java.io.Closeable
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * Abre conexiones de red Android y enlaza cada POST a una red celular o Wi-Fi concreta.
 * La sesión agrupa solicitudes para no cambiar de transporte a mitad de una sincronización.
 */
class ApiNetworkClient(context: Context) {
	private val connectivityManager =
		context.getSystemService(ConnectivityManager::class.java)
			?: error("ConnectivityManager no disponible")

	/** Solicita ambas redes posibles y devuelve una sesión que libera sus callbacks al cerrarse. */
	fun openSession(): Session {
		val cellular = requestNetwork(
			NetworkCapabilities.TRANSPORT_CELLULAR,
			"celular",
		)
		val wifi = requestNetwork(
			NetworkCapabilities.TRANSPORT_WIFI,
			"Wi-Fi",
		)
		Log.i(
			TAG,
			"Redes API disponibles: celular=${cellular?.network != null}, Wi-Fi=${wifi?.network != null}",
		)
		return Session(cellular, wifi)
	}

	/** Espera la red pedida hasta el límite configurado y libera el callback si no aparece. */
	private fun requestNetwork(transport: Int, label: String): NetworkLease? {
		val request = NetworkRequest.Builder()
			.addTransportType(transport)
			.addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
			.build()
		val network = AtomicReference<Network?>()
		val available = CountDownLatch(1)
		val callback = object : ConnectivityManager.NetworkCallback() {
			override fun onAvailable(availableNetwork: Network) {
				Log.i(TAG, "Red $label disponible")
				val linkProperties = connectivityManager.getLinkProperties(availableNetwork)
				Log.i(
					TAG,
					"Propiedades red $label: linkAddresses=${linkProperties?.linkAddresses}, " +
						"dnsServers=${linkProperties?.dnsServers}, routes=${linkProperties?.routes}",
				)
				network.set(availableNetwork)
				available.countDown()
			}

			override fun onUnavailable() {
				Log.w(TAG, "Red $label no disponible")
				available.countDown()
			}

			override fun onLost(lostNetwork: Network) {
				// El lease observa esta referencia y evita enviar por una red que ya se perdió.
				Log.w(TAG, "Red $label perdida")
				network.compareAndSet(lostNetwork, null)
			}
		}

		try {
			connectivityManager.requestNetwork(request, callback, NETWORK_REQUEST_TIMEOUT_MS)
		} catch (error: RuntimeException) {
			Log.e(TAG, "No se pudo solicitar la red $label", error)
			return null
		}

		try {
			available.await(NETWORK_REQUEST_TIMEOUT_MS.toLong(), TimeUnit.MILLISECONDS)
		} catch (error: InterruptedException) {
			Thread.currentThread().interrupt()
			Log.w(TAG, "Se interrumpió la espera de la red $label", error)
		}

		if (network.get() == null) {
			runCatching { connectivityManager.unregisterNetworkCallback(callback) }
			return null
		}
		return NetworkLease(callback, network)
	}

	inner class Session internal constructor(
		private val cellular: NetworkLease?,
		private val wifi: NetworkLease?,
	) : Closeable {
		/**
		 * Prueba las URL y redes disponibles en orden; conserva la última excepción
		 * para que el llamador reciba un fallo explícito si todas las rutas fallan.
		 */
		fun post(
			baseUrl: String,
			endpoint: String,
			payload: JSONObject,
			token: String?,
		): Pair<Int, String> {
			val networks = availableNetworks(baseUrl)
			if (networks.isEmpty()) {
				throw IOException("No hay una red celular ni Wi-Fi disponible para la API.")
			}

			var lastError: IOException? = null
			for ((label, network) in networks) {
				try {
					Log.i(TAG, "Enviando $endpoint por $label a $baseUrl")
					return postOnNetwork(network, baseUrl, endpoint, payload, token)
				} catch (error: IOException) {
					Log.w(TAG, "Falló $endpoint por $label: ${error.message}", error)
					lastError = error
				}
			}
			throw lastError ?: IOException("No se pudo enviar la solicitud a la API.")
		}

		fun get(
			baseUrl: String,
			endpoint: String,
			token: String?,
		): Pair<Int, String> {
			val networks = availableNetworks(baseUrl)
			if (networks.isEmpty()) {
				throw IOException("No hay una red celular ni Wi-Fi disponible para la API.")
			}

			var lastError: IOException? = null
			for ((label, network) in networks) {
				try {
					Log.i(TAG, "Consultando $endpoint por $label a $baseUrl")
					return requestOnNetwork(network, baseUrl, endpoint, token, "GET")
				} catch (error: IOException) {
					Log.w(TAG, "Falló $endpoint por $label: ${error.message}", error)
					lastError = error
				}
			}
			throw lastError ?: IOException("No se pudo consultar la API.")
		}

		fun download(
			baseUrl: String,
			endpoint: String,
			token: String?,
			destination: File,
		) {
			val networks = availableNetworks(baseUrl)
			if (networks.isEmpty()) {
				throw IOException("No hay una red celular ni Wi-Fi disponible para la API.")
			}

			var lastError: IOException? = null
			for ((label, network) in networks) {
				try {
					Log.i(TAG, "Descargando $endpoint por $label a $baseUrl")
					downloadOnNetwork(network, baseUrl, endpoint, token, destination)
					return
				} catch (error: IOException) {
					Log.w(TAG, "Falló la descarga por $label: ${error.message}", error)
					lastError = error
				}
			}
			throw lastError ?: IOException("No se pudo descargar la APK.")
		}

		private fun availableNetworks(baseUrl: String): List<Pair<String, Network>> {
			// Usa únicamente el endpoint configurado; no intenta dominios ni rutas alternas.
			val networks = listOfNotNull(
				cellular?.network?.get()?.let { "celular" to it },
				wifi?.network?.get()?.let { "Wi-Fi" to it },
			)
			return if (baseUrl == DEFAULT_API_BASE_URL) {
				networks.sortedBy { if (it.first == "Wi-Fi") 0 else 1 }
			} else {
				networks
			}
		}

		override fun close() {
			// Desregistra solicitudes de red y evita retener callbacks de Android.
			cellular?.close()
			wifi?.close()
		}
	}

	/** Realiza un POST JSON ligado a Network; siempre desconecta el socket al finalizar. */
	private fun postOnNetwork(
		network: Network,
		baseUrl: String,
		endpoint: String,
		payload: JSONObject,
		token: String?,
	): Pair<Int, String> {
		val connection = openApiConnection(network, baseUrl, endpoint)
		try {
			connection.requestMethod = "POST"
			connection.doOutput = true
			connection.setRequestProperty("Content-Type", "application/json")
			if (token != null) connection.setRequestProperty("Authorization", "Device $token")
			connection.outputStream.use { output ->
				output.write(payload.toString().toByteArray(Charsets.UTF_8))
			}
			val status = connection.responseCode
			val bodyStream = if (status in 200..299) connection.inputStream else connection.errorStream
			val body = bodyStream?.bufferedReader()?.use { it.readText() }.orEmpty()
			return status to body
		} finally {
			connection.disconnect()
		}
	}

	private fun requestOnNetwork(
		network: Network,
		baseUrl: String,
		endpoint: String,
		token: String?,
		method: String,
	): Pair<Int, String> {
		val connection = openApiConnection(network, baseUrl, endpoint)
		try {
			connection.requestMethod = method
			if (token != null) connection.setRequestProperty("Authorization", "Device $token")
			val status = connection.responseCode
			val bodyStream = if (status in 200..299) connection.inputStream else connection.errorStream
			val body = bodyStream?.bufferedReader()?.use { it.readText() }.orEmpty()
			return status to body
		} finally {
			connection.disconnect()
		}
	}

	private fun downloadOnNetwork(
		network: Network,
		baseUrl: String,
		endpoint: String,
		token: String?,
		destination: File,
	) {
		val connection = openApiConnection(network, baseUrl, endpoint)
		val temporaryFile = File(destination.parentFile, "${destination.name}.part")
		try {
			connection.requestMethod = "GET"
			if (token != null) connection.setRequestProperty("Authorization", "Device $token")
			val status = connection.responseCode
			if (status !in 200..299) {
				val body = connection.errorStream?.bufferedReader()?.use { it.readText() }.orEmpty()
				throw IOException("La descarga respondió HTTP $status: $body")
			}
			connection.inputStream.use { input ->
				temporaryFile.outputStream().use { output -> input.copyTo(output) }
			}
			if (!temporaryFile.renameTo(destination)) {
				throw IOException("No se pudo guardar la APK descargada.")
			}
		} catch (error: IOException) {
			temporaryFile.delete()
			throw error
		} finally {
			connection.disconnect()
		}
	}

	private fun openApiConnection(
		network: Network,
		baseUrl: String,
		endpoint: String,
	): HttpURLConnection {
		val url = URL("$baseUrl$endpoint")
		// Limita las conexiones a HTTP y al host/puerto donde está publicado el backend.
		val isConfiguredApi =
			url.protocol.equals("http", ignoreCase = true) &&
			url.host == INTERNAL_API_HOST &&
			url.port == INTERNAL_API_PORT
		require(isConfiguredApi) {
			"Solo se permiten conexiones HTTP al API interno configurado."
		}
		Log.w(TAG, "Usando HTTP sin cifrar para la API interna en $INTERNAL_API_HOST:$INTERNAL_API_PORT.")
		return (network.openConnection(url) as HttpURLConnection).apply {
			connectTimeout = CONNECT_TIMEOUT_MS
			readTimeout = READ_TIMEOUT_MS
		}
	}

	internal inner class NetworkLease(
		private val callback: ConnectivityManager.NetworkCallback,
		val network: AtomicReference<Network?>,
	) : Closeable {
		/** Libera el callback de solicitud aunque Android ya haya invalidado la red. */
		override fun close() {
			runCatching {
				connectivityManager.unregisterNetworkCallback(callback)
			}.onFailure { error ->
				Log.w(TAG, "No se pudo liberar una red solicitada", error)
			}
		}
	}

	private companion object {
		const val TAG = "JamnexApiNetwork"
		// URL única usada por Flutter y por el trabajador de sincronización en segundo plano.
		const val DEFAULT_API_BASE_URL = "http://10.14.64.15:8000/api"
		// Host y puerto del backend; el cliente rechaza cualquier otro destino o protocolo.
		const val INTERNAL_API_HOST = "10.14.64.15"
		const val INTERNAL_API_PORT = 8000
		// Límites de espera para adquirir red y completar solicitudes HTTP.
		const val NETWORK_REQUEST_TIMEOUT_MS = 20_000
		const val CONNECT_TIMEOUT_MS = 8_000
		const val READ_TIMEOUT_MS = 20_000
	}
}
