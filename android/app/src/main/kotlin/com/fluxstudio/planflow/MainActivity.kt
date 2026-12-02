package com.fluxstudio.planflow

import android.Manifest
import android.app.NotificationManager
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.ActivityInfo
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.util.Log
import android.provider.CalendarContract
import android.provider.Settings
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat
import com.fluxstudio.planflow.PlanFlowLaunchIntentClassifier.Decision
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.android.FlutterActivity
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.sharedpreferences.SharedPreferencesPlugin
import java.util.Locale
import java.util.UUID
import java.util.concurrent.atomic.AtomicLong

class MainActivity : FlutterActivity() {
    private var pendingLauncherEntrySeq: Long? = null
    private var freshColdLauncherEntry = false

    override fun onCreate(savedInstanceState: Bundle?) {
        intent?.let {
            // Observe a fresh icon launch for Dart restore precedence. The
            // original MAIN intent still follows the pass-through path.
            freshColdLauncherEntry = PlanFlowLaunchIntentClassifier.isFreshColdLauncherEntry(
                action = it.action,
                categories = it.categories.orEmpty(),
                hasData = it.data != null,
                flags = it.flags,
                isRestore = savedInstanceState != null,
            )
            prepareLaunchIntent(it, fromNewIntent = false, isRestore = savedInstanceState != null)
        }
        super.onCreate(savedInstanceState)
        // Flutter SafeArea가 시스템 인셋을 직접 처리하도록 edge-to-edge를 사용한다.
        // WindowCompat API는 deprecated status/navigation bar API를 사용하지 않는다.
        WindowCompat.setDecorFitsSystemWindows(window, false)

        // 휴대폰은 세로 고정하되, 태블릿은 사용자가 가로/세로를 선택할 수 있게 한다.
        requestedOrientation = if (resources.configuration.smallestScreenWidthDp >= 600) {
            ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED
        } else {
            ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(prepareLaunchIntent(intent, fromNewIntent = true, isRestore = false))
    }

    private fun prepareLaunchIntent(
        incoming: Intent,
        fromNewIntent: Boolean,
        isRestore: Boolean,
    ): Intent {
        val route = incoming.data?.takeIf { it.isHierarchical }
        val decision = PlanFlowLaunchIntentClassifier.classify(
            action = incoming.action,
            categories = incoming.categories.orEmpty(),
            scheme = route?.scheme,
            host = route?.host,
            flags = incoming.flags,
            isRestore = isRestore,
            fromNewIntent = fromNewIntent,
            alreadyTagged = route?.getQueryParameter(PlanFlowLaunchIntentClassifier.LAUNCH_TOKEN_PARAMETER) != null,
        )
        var token: String? = null
        val delivered = when (decision) {
            Decision.TAG_ROUTE -> {
                val newToken = "$launchNonce-${launchSequence.incrementAndGet()}"
                token = newToken
                val tagged = checkNotNull(route).buildUpon()
                    .appendQueryParameter(PlanFlowLaunchIntentClassifier.LAUNCH_TOKEN_PARAMETER, newToken)
                    .build()
                // A newer route tap supersedes a launcher entry Dart has not taken yet.
                pendingLauncherEntrySeq = null
                Intent(incoming).apply { setDataAndType(tagged, type) }.also(::setIntent)
            }
            Decision.LAUNCHER_ENTRY -> {
                pendingLauncherEntrySeq = launchSequence.incrementAndGet()
                incoming.also(::setIntent)
            }
            Decision.SANITIZE_STALE -> incoming.withoutPlanFlowRoute().also {
                if (!fromNewIntent) setIntent(it)
            }
            Decision.PASS_THROUGH -> incoming
        }
        logWidgetIntentDiagnostics(
            source = if (fromNewIntent) "onNewIntent" else "onCreate",
            targetIntent = incoming,
            savedInstanceStateIsNull = if (fromNewIntent) null else !isRestore,
            decision = decision,
            token = token,
        )
        return delivered
    }

    private fun Intent.withoutPlanFlowRoute(): Intent = Intent(this).apply {
        action = Intent.ACTION_MAIN
        data = null
    }

    private fun logWidgetIntentDiagnostics(
        source: String,
        targetIntent: Intent,
        savedInstanceStateIsNull: Boolean?,
        decision: Decision,
        token: String?,
    ) {
        try {
            val action = when (val value = targetIntent.action) {
                Intent.ACTION_MAIN, Intent.ACTION_VIEW, Intent.ACTION_SEND, Intent.ACTION_SEND_MULTIPLE,
                PlanFlowLaunchIntentClassifier.WIDGET_LAUNCH_ACTION -> value
                null -> "none"
                else -> "other"
            }
            val data = when (targetIntent.data?.scheme?.lowercase(Locale.ROOT)) {
                "planflow" -> when (val host = targetIntent.data?.host?.lowercase(Locale.ROOT)) {
                    "voice", "voice-launcher", "calendar", "event", "group-invite", "group-calendar",
                    "auth-callback" -> "planflow://$host"
                    else -> "planflow:<redacted>"
                }
                "content" -> "content:<redacted>"
                else -> if (targetIntent.data == null) "none" else "<redacted>"
            }
            val flagsHex = Integer.toHexString(targetIntent.flags)
            Log.d(
                "PlanFlowWidgetIntent",
                "source=$source action=$action data=$data flags=0x$flagsHex " +
                    "savedInstanceStateIsNull=$savedInstanceStateIsNull isTaskRoot=$isTaskRoot " +
                    "decision=$decision token=$token launcherSeq=$pendingLauncherEntrySeq " +
                    "freshColdLauncherEntry=$freshColdLauncherEntry",
            )
        } catch (_: Exception) {
            // 진단 로깅 실패는 앱 동작에 영향을 주면 안 됨 (best-effort).
        }
    }

    companion object {
        private const val REQUEST_MICROPHONE_PERMISSION = 4310
        private const val REQUEST_LOCATION_PERMISSION = 4311
        private const val REQUEST_BACKGROUND_LOCATION_PERMISSION = 4313
        private const val REQUEST_CALENDAR_PERMISSION = 4312
        private val launchNonce = UUID.randomUUID().toString()
        private val launchSequence = AtomicLong()
    }

    private var planFlowStt: PlanFlowSttChannel? = null
    private var settingsChannel: MethodChannel? = null
    private var permissionsChannel: MethodChannel? = null
    private var microphonePermissionResult: MethodChannel.Result? = null
    private var locationPermissionResult: MethodChannel.Result? = null
    private var backgroundLocationPermissionResult: MethodChannel.Result? = null
    private var calendarPermissionResult: MethodChannel.Result? = null
    private var currentLocationResult: MethodChannel.Result? = null
    private var currentLocationListener: LocationListener? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun getInitialRoute(): String {
        val data = intent?.data
        if (data?.scheme == "planflow") {
            return "/"
        }
        return super.getInitialRoute() ?: "/"
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        // Register this lightweight, required plugin before Flutter's generated
        // registrant. A transitive plugin can throw during cold-start
        // registration; if that aborts the generated list before shared prefs,
        // Supabase auth and every preferences consumer lose their channel.
        try {
            flutterEngine.plugins.add(SharedPreferencesPlugin())
        } catch (error: Throwable) {
            Log.w("PlanFlow", "SharedPreferences pre-registration skipped", error)
        }
        super.configureFlutterEngine(flutterEngine)
        planFlowStt = PlanFlowSttChannel(this, flutterEngine)
        settingsChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "planflow/android_settings",
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "consumeHomeWidgetLaunch" -> {
                        // A delayed confirmation must not clear a later tap or a launcher intent.
                        try {
                            val activeIntent = intent
                            val route = activeIntent?.data?.takeIf { it.isHierarchical }
                            val expectedToken = (call.arguments as? Map<*, *>)?.get("launchToken") as? String
                            if (activeIntent != null && route != null &&
                                PlanFlowLaunchIntentClassifier.canConsumeRoute(
                                    activeIntent.action,
                                    route.scheme,
                                    route.host,
                                    route.getQueryParameter(PlanFlowLaunchIntentClassifier.LAUNCH_TOKEN_PARAMETER),
                                    expectedToken,
                                )
                            ) {
                                setIntent(activeIntent.withoutPlanFlowRoute())
                            }
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    "takeLauncherEntry" -> {
                        val entry = pendingLauncherEntrySeq
                        pendingLauncherEntrySeq = null
                        result.success(entry)
                    }
                    "isFreshColdLauncherEntry" -> result.success(freshColdLauncherEntry)
                    "openNotificationSettings" -> {
                        result.success(openNotificationSettings())
                    }
                    "openNotificationChannelSettings" -> {
                        val channelId = call.argument<String>("channelId")
                        result.success(openNotificationChannelSettings(channelId))
                    }
                    "canUseFullScreenIntent" -> {
                        result.success(canUseFullScreenIntent())
                    }
                    else -> result.notImplemented()
                }
            }
        }
        permissionsChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "planflow/android_permissions",
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "checkMicrophonePermission" -> result.success(hasMicrophonePermission())
                    "requestMicrophonePermission" -> requestMicrophonePermission(result)
                    "checkLocationPermission" -> result.success(hasLocationPermission())
                    "requestLocationPermission" -> requestLocationPermission(result)
                    "checkBackgroundLocationPermission" -> result.success(backgroundLocationPermissionStatus())
                    "requestBackgroundLocationPermission" -> requestBackgroundLocationPermission(result)
                    "checkCalendarPermission" -> result.success(hasCalendarPermission())
                    "requestCalendarPermission" -> requestCalendarPermission(result)
                    "getLastKnownLocation" -> result.success(getLastKnownLocationMap())
                    "getCurrentLocation" -> requestCurrentLocation(result)
                    "listDeviceCalendars" -> result.success(listDeviceCalendars())
                    "listDeviceCalendarEvents" -> {
                        val calendarIds = call.argument<List<Any>>("calendarIds")
                            ?.mapNotNull { it.toString().toLongOrNull() }
                        val startMillis = call.argument<Number>("startMillis")?.toLong()
                            ?: (System.currentTimeMillis() - 24L * 60L * 60L * 1000L)
                        val endMillis = call.argument<Number>("endMillis")?.toLong()
                            ?: (System.currentTimeMillis() + 365L * 24L * 60L * 60L * 1000L)
                        result.success(
                            listDeviceCalendarEvents(
                                calendarIds = calendarIds,
                                startMillis = startMillis,
                                endMillis = endMillis,
                            ),
                        )
                    }
                    "upsertDeviceCalendarEvent" -> {
                        val eventKey = call.argument<String>("eventKey")
                        val title = call.argument<String>("title")
                        val description = call.argument<String>("description")
                        val location = call.argument<String>("location")
                        val startMillis = call.argument<Number>("startMillis")?.toLong()
                        val endMillis = call.argument<Number>("endMillis")?.toLong()
                        val allDay = call.argument<Boolean>("allDay") ?: false
                        result.success(
                            upsertDeviceCalendarEvent(
                                eventKey = eventKey,
                                title = title,
                                description = description,
                                location = location,
                                startMillis = startMillis,
                                endMillis = endMillis,
                                allDay = allDay,
                            ),
                        )
                    }
                    "openAppSettings" -> result.success(openAppSettings())
                    "openAlarmSettings" -> result.success(openAlarmSettings())
                    "isIgnoringBatteryOptimizations" -> result.success(isIgnoringBatteryOptimizations())
                    "requestIgnoreBatteryOptimizations" -> result.success(requestIgnoreBatteryOptimizations())
                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun onDestroy() {
        finishCurrentLocationRequest(null)
        planFlowStt?.dispose()
        planFlowStt = null
        settingsChannel?.setMethodCallHandler(null)
        settingsChannel = null
        permissionsChannel?.setMethodCallHandler(null)
        permissionsChannel = null
        super.onDestroy()
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        val granted = grantResults.isNotEmpty() &&
            grantResults.any { it == PackageManager.PERMISSION_GRANTED }
        when (requestCode) {
            REQUEST_MICROPHONE_PERMISSION -> {
                microphonePermissionResult?.success(granted)
                microphonePermissionResult = null
            }
            REQUEST_LOCATION_PERMISSION -> {
                locationPermissionResult?.success(granted)
                locationPermissionResult = null
            }
            REQUEST_BACKGROUND_LOCATION_PERMISSION -> {
                backgroundLocationPermissionResult?.success(backgroundLocationPermissionStatus())
                backgroundLocationPermissionResult = null
            }
            REQUEST_CALENDAR_PERMISSION -> {
                calendarPermissionResult?.success(granted)
                calendarPermissionResult = null
            }
        }
    }

    private fun openNotificationSettings(): Boolean {
        return try {
            val intent = if (android.os.Build.VERSION.SDK_INT >= 26) {
                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                    putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                }
            } else {
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                    data = Uri.parse("package:$packageName")
                }
            }
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(intent)
            true
        } catch (_: Exception) {
            try {
                val fallback = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                    data = Uri.parse("package:$packageName")
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                startActivity(fallback)
                true
            } catch (_: Exception) {
                false
            }
        }
    }

    private fun openNotificationChannelSettings(channelId: String?): Boolean {
        if (channelId.isNullOrBlank() || android.os.Build.VERSION.SDK_INT < 26) {
            return openNotificationSettings()
        }
        return try {
            val intent = Intent(Settings.ACTION_CHANNEL_NOTIFICATION_SETTINGS).apply {
                putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                putExtra(Settings.EXTRA_CHANNEL_ID, channelId)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            true
        } catch (_: Exception) {
            openNotificationSettings()
        }
    }

    private fun canUseFullScreenIntent(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            return true
        }
        return try {
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.canUseFullScreenIntent()
        } catch (_: Exception) {
            false
        }
    }

    private fun openAppSettings(): Boolean {
        return try {
            val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                data = Uri.parse("package:$packageName")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun openAlarmSettings(): Boolean {
        if (android.os.Build.VERSION.SDK_INT < android.os.Build.VERSION_CODES.S) {
            return openAppSettings()
        }
        return try {
            val intent = Intent(android.provider.Settings.ACTION_REQUEST_SCHEDULE_EXACT_ALARM).apply {
                data = Uri.parse("package:$packageName")
            }
            // Activity context에서 NEW_TASK를 강제로 붙이지 않는다. 일부 OEM에서
            // special-access 화면을 바로 닫아버리는 사례가 있어, 실제로 처리할
            // Activity가 확인될 때만 현재 task 위에 연다.
            if (intent.resolveActivity(packageManager) == null) {
                false
            } else {
                startActivity(intent)
                true
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun isIgnoringBatteryOptimizations(): Boolean {
        return try {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            pm.isIgnoringBatteryOptimizations(packageName)
        } catch (_: Exception) {
            // PowerManager 접근 실패 시 허용된 것으로 간주해 흐름을 막지 않는다.
            true
        }
    }

    /**
     * ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS 로 원탭 허용 다이얼로그 시도.
     * 실패 시 ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS(목록) 으로 폴백.
     * 어떤 경우에도 true를 반환해 Flutter 쪽이 화면 전환 여부를 알게 한다.
     */
    private fun requestIgnoreBatteryOptimizations(): Boolean {
        return try {
            val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                data = Uri.parse("package:$packageName")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            true
        } catch (_: Exception) {
            try {
                val fallback = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                startActivity(fallback)
                true
            } catch (_: Exception) {
                false
            }
        }
    }

    private fun requestMicrophonePermission(result: MethodChannel.Result) {
        if (hasMicrophonePermission()) {
            result.success(true)
            return
        }

        if (microphonePermissionResult != null) {
            result.success(false)
            return
        }

        microphonePermissionResult = result
        ActivityCompat.requestPermissions(
            this,
            arrayOf(Manifest.permission.RECORD_AUDIO),
            REQUEST_MICROPHONE_PERMISSION,
        )
    }

    private fun hasMicrophonePermission(): Boolean {
        return ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.RECORD_AUDIO,
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun hasLocationPermission(): Boolean {
        val fine = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.ACCESS_FINE_LOCATION,
        ) == PackageManager.PERMISSION_GRANTED
        val coarse = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.ACCESS_COARSE_LOCATION,
        ) == PackageManager.PERMISSION_GRANTED
        return fine || coarse
    }

    private fun requestLocationPermission(result: MethodChannel.Result) {
        if (hasLocationPermission()) {
            result.success(true)
            return
        }

        if (locationPermissionResult != null) {
            result.success(false)
            return
        }

        locationPermissionResult = result
        ActivityCompat.requestPermissions(
            this,
            arrayOf(
                Manifest.permission.ACCESS_FINE_LOCATION,
                Manifest.permission.ACCESS_COARSE_LOCATION,
            ),
            REQUEST_LOCATION_PERMISSION,
        )
    }

    private fun backgroundLocationPermissionStatus(): String {
        if (!hasLocationPermission()) return "denied"
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return "granted"
        return if (ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.ACCESS_BACKGROUND_LOCATION,
            ) == PackageManager.PERMISSION_GRANTED
        ) "granted" else "denied"
    }

    private fun requestBackgroundLocationPermission(result: MethodChannel.Result) {
        if (!hasLocationPermission()) {
            result.success("denied")
            return
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q ||
            backgroundLocationPermissionStatus() == "granted"
        ) {
            result.success("granted")
            return
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val opened = openAppSettings()
            result.success(if (opened) "settingsRequired" else "error")
            return
        }
        if (backgroundLocationPermissionResult != null) {
            result.success("denied")
            return
        }
        backgroundLocationPermissionResult = result
        ActivityCompat.requestPermissions(
            this,
            arrayOf(Manifest.permission.ACCESS_BACKGROUND_LOCATION),
            REQUEST_BACKGROUND_LOCATION_PERMISSION,
        )
    }

    private fun hasCalendarPermission(): Boolean {
        val readGranted = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.READ_CALENDAR,
        ) == PackageManager.PERMISSION_GRANTED
        val writeGranted = ContextCompat.checkSelfPermission(
            this,
            Manifest.permission.WRITE_CALENDAR,
        ) == PackageManager.PERMISSION_GRANTED
        return readGranted && writeGranted
    }

    private fun requestCalendarPermission(result: MethodChannel.Result) {
        if (hasCalendarPermission()) {
            result.success(true)
            return
        }

        if (calendarPermissionResult != null) {
            result.success(false)
            return
        }

        calendarPermissionResult = result
        ActivityCompat.requestPermissions(
            this,
            arrayOf(
                Manifest.permission.READ_CALENDAR,
                Manifest.permission.WRITE_CALENDAR,
            ),
            REQUEST_CALENDAR_PERMISSION,
        )
    }

    private fun getLastKnownLocationMap(): Map<String, Double>? {
        if (!hasLocationPermission()) {
            return null
        }

        return try {
            val manager = getSystemService(Context.LOCATION_SERVICE) as LocationManager
            val providers = listOf(
                LocationManager.GPS_PROVIDER,
                LocationManager.NETWORK_PROVIDER,
                LocationManager.PASSIVE_PROVIDER,
            )
            val location = providers
                .mapNotNull { provider -> safeLastKnownLocation(manager, provider) }
                .maxByOrNull { it.time }
            if (location == null) {
                null
            } else {
                mapOf(
                    "latitude" to location.latitude,
                    "longitude" to location.longitude,
                )
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun requestCurrentLocation(result: MethodChannel.Result) {
        if (!hasLocationPermission()) {
            result.success(null)
            return
        }
        if (currentLocationResult != null) {
            result.success(getLastKnownLocationMap())
            return
        }

        val manager = getSystemService(Context.LOCATION_SERVICE) as LocationManager
        val provider = listOf(
            LocationManager.GPS_PROVIDER,
            LocationManager.NETWORK_PROVIDER,
            LocationManager.PASSIVE_PROVIDER,
        ).firstOrNull { providerName ->
            try {
                manager.isProviderEnabled(providerName)
            } catch (_: Exception) {
                false
            }
        }

        if (provider == null) {
            result.success(getLastKnownLocationMap())
            return
        }

        currentLocationResult = result
        val listener = object : LocationListener {
            override fun onLocationChanged(location: Location) {
                finishCurrentLocationRequest(
                    mapOf(
                        "latitude" to location.latitude,
                        "longitude" to location.longitude,
                    ),
                )
            }

            @Deprecated("Deprecated in Java")
            override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) = Unit
            override fun onProviderEnabled(provider: String) = Unit
            override fun onProviderDisabled(provider: String) = Unit
        }
        currentLocationListener = listener
        mainHandler.postDelayed({
            finishCurrentLocationRequest(getLastKnownLocationMap())
        }, 10000L)

        try {
            manager.requestSingleUpdate(provider, listener, Looper.getMainLooper())
        } catch (_: Exception) {
            finishCurrentLocationRequest(getLastKnownLocationMap())
        }
    }

    private fun finishCurrentLocationRequest(value: Map<String, Double>?) {
        val result = currentLocationResult ?: return
        val listener = currentLocationListener
        currentLocationResult = null
        currentLocationListener = null
        if (listener != null) {
            try {
                val manager = getSystemService(Context.LOCATION_SERVICE) as LocationManager
                manager.removeUpdates(listener)
            } catch (_: Exception) {
                // Best-effort cleanup only.
            }
        }
        result.success(value)
    }

    private fun safeLastKnownLocation(
        manager: LocationManager,
        provider: String,
    ): Location? {
        return try {
            if (manager.isProviderEnabled(provider)) {
                manager.getLastKnownLocation(provider)
            } else {
                null
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun listDeviceCalendars(): List<Map<String, Any?>> {
        if (!hasCalendarPermission()) {
            return emptyList()
        }

        val projection = arrayOf(
            CalendarContract.Calendars._ID,
            CalendarContract.Calendars.NAME,
            CalendarContract.Calendars.CALENDAR_DISPLAY_NAME,
            CalendarContract.Calendars.ACCOUNT_NAME,
            CalendarContract.Calendars.ACCOUNT_TYPE,
            CalendarContract.Calendars.OWNER_ACCOUNT,
            CalendarContract.Calendars.IS_PRIMARY,
            CalendarContract.Calendars.VISIBLE,
            CalendarContract.Calendars.SYNC_EVENTS,
            CalendarContract.Calendars.CALENDAR_ACCESS_LEVEL,
        )

        val calendars = mutableListOf<Map<String, Any?>>()
        try {
            contentResolver.query(
                CalendarContract.Calendars.CONTENT_URI,
                projection,
                null,
                null,
                "${CalendarContract.Calendars.CALENDAR_DISPLAY_NAME} COLLATE LOCALIZED ASC",
            )?.use { cursor ->
                while (cursor.moveToNext()) {
                    calendars.add(
                        mapOf(
                            "id" to cursor.getLongOrNull(0)?.toString(),
                            "name" to cursor.getStringOrNull(1),
                            "displayName" to cursor.getStringOrNull(2),
                            "accountName" to cursor.getStringOrNull(3),
                            "accountType" to cursor.getStringOrNull(4),
                            "ownerAccount" to cursor.getStringOrNull(5),
                            "isPrimary" to cursor.getBooleanOrNull(6),
                            "visible" to cursor.getBooleanOrNull(7),
                            "syncEvents" to cursor.getBooleanOrNull(8),
                            "accessLevel" to cursor.getLongOrNull(9),
                        ),
                    )
                }
            }
        } catch (error: Exception) {
            return listOf(mapOf("error" to (error.message ?: error.javaClass.simpleName)))
        }
        return calendars
    }

    private fun listDeviceCalendarEvents(
        calendarIds: List<Long>?,
        startMillis: Long,
        endMillis: Long,
    ): List<Map<String, Any?>> {
        if (!hasCalendarPermission()) {
            return emptyList()
        }

        val projection = arrayOf(
            CalendarContract.Instances.EVENT_ID,
            CalendarContract.Instances.CALENDAR_ID,
            CalendarContract.Instances.TITLE,
            CalendarContract.Instances.DESCRIPTION,
            CalendarContract.Instances.EVENT_LOCATION,
            CalendarContract.Instances.BEGIN,
            CalendarContract.Instances.END,
            CalendarContract.Instances.ALL_DAY,
            CalendarContract.Instances.LAST_DATE,
            CalendarContract.Instances.DTSTART,
            CalendarContract.Instances.DTEND,
            CalendarContract.Events.UID_2445,
        )

        val uri = CalendarContract.Instances.CONTENT_URI.buildUpon().apply {
            appendPath(startMillis.toString())
            appendPath(endMillis.toString())
        }.build()

        val selection: String?
        val selectionArgs: Array<String>?
        if (calendarIds.isNullOrEmpty()) {
            selection = null
            selectionArgs = null
        } else {
            selection = "${CalendarContract.Instances.CALENDAR_ID} IN (${calendarIds.joinToString(",") { "?" }})"
            selectionArgs = calendarIds.map { it.toString() }.toTypedArray()
        }

        val events = mutableListOf<Map<String, Any?>>()
        try {
            contentResolver.query(
                uri,
                projection,
                selection,
                selectionArgs,
                "${CalendarContract.Instances.BEGIN} ASC",
            )?.use { cursor ->
                while (cursor.moveToNext()) {
                    events.add(
                        mapOf(
                            "eventId" to cursor.getLongOrNull(0)?.toString(),
                            "calendarId" to cursor.getLongOrNull(1)?.toString(),
                            "title" to cursor.getStringOrNull(2),
                            "description" to cursor.getStringOrNull(3),
                            "location" to cursor.getStringOrNull(4),
                            "beginMillis" to cursor.getLongOrNull(5),
                            "endMillis" to cursor.getLongOrNull(6),
                            "allDay" to cursor.getBooleanOrNull(7),
                            "lastDateMillis" to cursor.getLongOrNull(8),
                            "dtstartMillis" to cursor.getLongOrNull(9),
                            "dtendMillis" to cursor.getLongOrNull(10),
                            "eventKey" to cursor.getStringOrNull(11),
                        ),
                    )
                }
            }
        } catch (error: Exception) {
            return listOf(mapOf("error" to (error.message ?: error.javaClass.simpleName)))
        }
        return events
    }

    private fun upsertDeviceCalendarEvent(
        eventKey: String?,
        title: String?,
        description: String?,
        location: String?,
        startMillis: Long?,
        endMillis: Long?,
        allDay: Boolean,
    ): Boolean {
        if (!hasCalendarPermission() ||
            eventKey.isNullOrBlank() ||
            title.isNullOrBlank() ||
            startMillis == null
        ) {
            return false
        }

        return try {
            val calendarId = findWritableCalendarId() ?: return false
            val safeEndMillis = endMillis?.takeIf { it > startMillis }
                ?: (startMillis + 30L * 60L * 1000L)
            val values = ContentValues().apply {
                put(CalendarContract.Events.CALENDAR_ID, calendarId)
                put(CalendarContract.Events.TITLE, title)
                put(CalendarContract.Events.DESCRIPTION, description)
                put(CalendarContract.Events.EVENT_LOCATION, location)
                put(CalendarContract.Events.DTSTART, startMillis)
                put(CalendarContract.Events.DTEND, safeEndMillis)
                put(CalendarContract.Events.ALL_DAY, if (allDay) 1 else 0)
                put(CalendarContract.Events.EVENT_TIMEZONE, "Asia/Seoul")
                put(CalendarContract.Events.UID_2445, eventKey)
            }

            val existingId = findEventIdByUid(eventKey)
            if (existingId == null) {
                contentResolver.insert(CalendarContract.Events.CONTENT_URI, values) != null
            } else {
                val uri = Uri.withAppendedPath(
                    CalendarContract.Events.CONTENT_URI,
                    existingId.toString(),
                )
                contentResolver.update(uri, values, null, null) > 0
            }
        } catch (_: Exception) {
            false
        }
    }

    private fun findWritableCalendarId(): Long? {
        val projection = arrayOf(
            CalendarContract.Calendars._ID,
            CalendarContract.Calendars.CALENDAR_DISPLAY_NAME,
            CalendarContract.Calendars.ACCOUNT_TYPE,
            CalendarContract.Calendars.CALENDAR_ACCESS_LEVEL,
            CalendarContract.Calendars.VISIBLE,
        )
        val candidates = mutableListOf<Pair<Long, Int>>()
        contentResolver.query(
            CalendarContract.Calendars.CONTENT_URI,
            projection,
            null,
            null,
            null,
        )?.use { cursor ->
            while (cursor.moveToNext()) {
                val id = cursor.getLongOrNull(0) ?: continue
                val name = cursor.getStringOrNull(1).orEmpty().lowercase(Locale.getDefault())
                val accountType = cursor.getStringOrNull(2).orEmpty().lowercase(Locale.getDefault())
                val accessLevel = cursor.getLongOrNull(3)?.toInt() ?: 0
                val visible = cursor.getBooleanOrNull(4) ?: true
                if (!visible || accessLevel < CalendarContract.Calendars.CAL_ACCESS_CONTRIBUTOR) {
                    continue
                }
                val priority = when {
                    accountType.contains("samsung") || name.contains("samsung") -> 0
                    accountType.contains("local") || name.contains("local") -> 1
                    accountType.contains("google") -> 3
                    else -> 2
                }
                candidates.add(id to priority)
            }
        }
        return candidates.minByOrNull { it.second }?.first
    }

    private fun findEventIdByUid(eventKey: String): Long? {
        val projection = arrayOf(CalendarContract.Events._ID)
        return contentResolver.query(
            CalendarContract.Events.CONTENT_URI,
            projection,
            "${CalendarContract.Events.UID_2445} = ?",
            arrayOf(eventKey),
            null,
        )?.use { cursor ->
            if (cursor.moveToFirst()) cursor.getLongOrNull(0) else null
        }
    }

    private fun android.database.Cursor.getStringOrNull(index: Int): String? {
        return if (isNull(index)) null else getString(index)
    }

    private fun android.database.Cursor.getLongOrNull(index: Int): Long? {
        return if (isNull(index)) null else getLong(index)
    }

    private fun android.database.Cursor.getBooleanOrNull(index: Int): Boolean? {
        return if (isNull(index)) null else getInt(index) != 0
    }
}

private class PlanFlowSttChannel(
    private val activity: FlutterActivity,
    flutterEngine: FlutterEngine,
) : RecognitionListener {
    private val channel = MethodChannel(
        flutterEngine.dartExecutor.binaryMessenger,
        "planflow/native_stt",
    )
    private var recognizer: SpeechRecognizer? = null
    private var listening = false
    private var userRequestedStop = false
    private var latestPartialText = ""
    private var stopSnapshotText = ""
    private var sessionId = 0
    private var restartAttempts = 0
    private var startGeneration = 0
    // A11: 청취 시도(attempt)별 리스너 신원. 매 rearm/restart마다 단조 증가하며,
    // 이전 시도에서 발생한 지연 콜백이 새 시도 이벤트로 오인되는 것을 차단한다.
    private var activeAttemptEpoch = 0L
    private var lastRestartAtMs = 0L
    private var listenMode = "dictation"
    private var listenSilenceMs = 30000L
    private var segmentedSessionMode = false
    private var warmupRetryUsed = false
    private var isDisposed = false

    // 음성인식 시작음(띠링) 억제용 — 세션 동안 시스템 사운드 음소거
    private val audioManager: AudioManager? =
        activity.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
    private var soundsMuted = false
    private val mutedStreams = intArrayOf(
        AudioManager.STREAM_SYSTEM,
        AudioManager.STREAM_NOTIFICATION,
        AudioManager.STREAM_MUSIC,
    )

    /** SpeechRecognizer 시작 beep 억제 — 세션 시작 시 음소거 */
    private fun muteRecognitionSounds() {
        if (soundsMuted) return
        val am = audioManager ?: return
        try {
            for (stream in mutedStreams) {
                am.adjustStreamVolume(stream, AudioManager.ADJUST_MUTE, 0)
            }
            soundsMuted = true
        } catch (_: Exception) {
            soundsMuted = false
        }
    }

    /** 세션 종료 시 음소거 해제 */
    private fun unmuteRecognitionSounds() {
        if (!soundsMuted) return
        val am = audioManager ?: return
        try {
            for (stream in mutedStreams) {
                am.adjustStreamVolume(stream, AudioManager.ADJUST_UNMUTE, 0)
            }
        } catch (_: Exception) {
            // best-effort
        } finally {
            soundsMuted = false
        }
    }

    /** dispose 후 호출을 무시하는 안전한 invokeMethod */
    private fun invokeIfActive(method: String, args: Any? = null) {
        if (isDisposed) return
        try { channel.invokeMethod(method, args) } catch (_: Exception) {}
    }

    private fun logPhase(phase: String, extras: Map<String, Any?> = emptyMap()) {
        val extraText = extras.entries.joinToString(" ") { (key, value) -> "$key=$value" }
        val message = buildString {
            append("[STT] phase=")
            append(phase)
            append(" session=")
            append(sessionId)
            append(" gen=")
            append(startGeneration)
            append(" mode=")
            append(listenMode)
            if (extraText.isNotBlank()) {
                append(' ')
                append(extraText)
            }
        }
        Log.d("PlanFlowStt", message)
    }

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    val args = call.arguments as? Map<*, *>
                    start(args)
                    result.success(true)
                }
                "stop" -> {
                    userRequestedStop = true
                    stopSnapshotText = latestPartialText
                    startGeneration += 1
                    logPhase("stop", mapOf("text" to stopSnapshotText.take(80)))
                    recognizer?.stopListening()
                    unmuteRecognitionSounds()
                    result.success(latestPartialText)
                }
                "cancel" -> {
                    userRequestedStop = true
                    cancel()
                    result.success(latestPartialText)
                }
                "clearPartial" -> {
                    latestPartialText = ""
                    result.success(true)
                }
                "resetTranscript" -> {
                    sessionId += 1
                    latestPartialText = ""
                    logPhase("reset_transcript")
                    if (listening && !userRequestedStop) {
                        // 별도 고정 타이머(300ms 블라인드 대기) 대신, 이미 검증된
                        // restartSoon(recreateRecognizer=true)을 재사용한다. recognizer를
                        // cancel+destroy 후 재생성해 이전 세션이 확실히 끝난 상태에서
                        // 재시작하므로 "취소 콜백을 못 받아 재시작이 조용히 실패"하는
                        // 레이스가 사라진다. 재시작 시 기존 'restarted' 이벤트가 그대로
                        // 발행되어 화면에 "다시 듣는 중" 안내도 자동으로 뜬다.
                        restartSoon(recreateRecognizer = true, reason = "reset_transcript")
                    } else {
                        recognizer?.cancel()
                    }
                    result.success(sessionId)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun start(args: Map<*, *>? = null) {
        if (!SpeechRecognizer.isRecognitionAvailable(activity)) {
            logPhase("start_unavailable")
            channel.invokeMethod("error", "unavailable")
            return
        }

        listenMode = args?.get("mode")?.toString()?.lowercase(Locale.getDefault())
            ?.takeIf { it == "conversation" || it == "dictation" }
            ?: "dictation"
        listenSilenceMs = (args?.get("silenceMs") as? Number)?.toLong()
            ?: if (listenMode == "conversation") {
                300000L
            } else {
                // 받아쓰기: 침묵 허용 120초. 말하다 1분 이상 쉬어도 안 끊김.
                120000L
            }
        // 세그먼트 세션 비활성화 (침묵 끊김 방지). 항상 단일 연속 세션으로 청취.
        segmentedSessionMode = false
        warmupRetryUsed = false

        listening = false
        startGeneration += 1
        invalidateCurrentAttempt()

        listening = true
        userRequestedStop = false
        latestPartialText = ""
        stopSnapshotText = ""
        restartAttempts = 0
        lastRestartAtMs = 0L
        sessionId += 1
        startGeneration += 1
        logPhase("start", mapOf("silenceMs" to listenSilenceMs))
        muteRecognitionSounds()  // 시작음(띠링) 억제
        rearmFreshRecognizer()
        startListening(attempt = "first")
    }

    /**
     * 이전 청취 시도(attempt)를 즉시 무효화하고 정리한다(새 인스턴스 arm은 없음).
     * 순서가 핵심: (1) epoch 무효화가 최우선. cancel/destroy 이후에도 서비스 큐에서
     * 배달되는 이전 시도의 지연 콜백이 어떤 log/상태/publish/재시작에도 도달하지
     * 않게 한다. (2) 그다음 리스너 탈착 -> cancel -> destroy.
     * start / restartSoon / cancel / dispose / restart_exhausted의 teardown으로 사용.
     */
    private fun invalidateCurrentAttempt() {
        activeAttemptEpoch += 1
        val oldRecognizer = recognizer
        recognizer = null
        try { oldRecognizer?.setRecognitionListener(null) } catch (_: Exception) {}
        try { oldRecognizer?.cancel() } catch (_: Exception) {}
        try { oldRecognizer?.destroy() } catch (_: Exception) {}
    }

    /**
     * 매 rearm/restart마다 새 SpeechRecognizer 인스턴스로 arm한다. 같은 인스턴스에
     * 리스너만 갈아끼우지 않는다: Android 내부 ListenerBinder가 큐에 남은 이전
     * 요청의 콜백을 '새 리스너'로 위임 배달할 수 있어(A11 로그 03.055/03.111),
     * 인스턴스 자체가 새것이어야 이전 시도와 완전히 분리된다. 등록되는 리스너도
     * 채널(this)이 아니라 epoch+인스턴스에 묶인 가드 어댑터다.
     */
    private fun rearmFreshRecognizer() {
        invalidateCurrentAttempt()
        // 기본 RecognitionService 사용 (ASI createOnDeviceSpeechRecognizer 대신).
        // ASI 온디바이스 엔진은 짧은 발화마다 끊고 시작음(beep)을 내므로,
        // 기본 엔진 + EXTRA_PREFER_OFFLINE=true로 끊김/beep을 줄이고 오프라인 유지.
        val freshRecognizer = SpeechRecognizer.createSpeechRecognizer(activity)
        recognizer = freshRecognizer
        freshRecognizer.setRecognitionListener(
            AttemptListener(epoch = activeAttemptEpoch, owningRecognizer = freshRecognizer),
        )
    }

    /** 콜백 신원 검사: 현재 시도의 epoch이자 현재 recognizer 인스턴스일 때만 true. */
    private fun isAttemptCurrent(epoch: Long, owningRecognizer: SpeechRecognizer): Boolean =
        epoch == activeAttemptEpoch && owningRecognizer === recognizer

    /**
     * 시도(attempt)마다 새로 등록되는 가드 어댑터. 신원이 현재 시도와 일치할 때만
     * 채널 핸들러로 넘긴다. 이전 시도의 지연 콜백은 로그/상태/publish/재시작
     * 어디에도 쓰지 않고 조용히 버린다(부수효과 없음).
     */
    private inner class AttemptListener(
        private val epoch: Long,
        private val owningRecognizer: SpeechRecognizer,
    ) : RecognitionListener {
        private fun active(): Boolean = isAttemptCurrent(epoch, owningRecognizer)

        override fun onReadyForSpeech(params: Bundle?) {
            if (!active()) return
            this@PlanFlowSttChannel.onReadyForSpeech(params)
        }

        override fun onBeginningOfSpeech() {
            if (!active()) return
            this@PlanFlowSttChannel.onBeginningOfSpeech()
        }

        override fun onRmsChanged(rmsdB: Float) {
            if (!active()) return
            this@PlanFlowSttChannel.onRmsChanged(rmsdB)
        }

        override fun onBufferReceived(buffer: ByteArray?) {
            if (!active()) return
            this@PlanFlowSttChannel.onBufferReceived(buffer)
        }

        override fun onEndOfSpeech() {
            if (!active()) return
            this@PlanFlowSttChannel.onEndOfSpeech()
        }

        override fun onError(error: Int) {
            if (!active()) return
            this@PlanFlowSttChannel.onError(error)
        }

        override fun onResults(results: Bundle?) {
            if (!active()) return
            this@PlanFlowSttChannel.onResults(results)
        }

        override fun onPartialResults(partialResults: Bundle?) {
            if (!active()) return
            this@PlanFlowSttChannel.onPartialResults(partialResults)
        }

        override fun onSegmentResults(segmentResults: Bundle) {
            if (!active()) return
            this@PlanFlowSttChannel.onSegmentResults(segmentResults)
        }

        override fun onEndOfSegmentedSession() {
            if (!active()) return
            this@PlanFlowSttChannel.onEndOfSegmentedSession()
        }

        override fun onEvent(eventType: Int, params: Bundle?) {
            if (!active()) return
            this@PlanFlowSttChannel.onEvent(eventType, params)
        }
    }

    private fun startListening(attempt: String = "retry") {
        if (!listening || userRequestedStop) {
            return
        }
        val effectiveSilenceMs = listenSilenceMs.coerceAtLeast(1000L)
        val minimumLengthMs = if (listenMode == "conversation") {
            maxOf(3000L, effectiveSilenceMs)
        } else {
            300000L
        }
        logPhase(
            "start_listening",
            mapOf(
                "attempt" to attempt,
                "silenceMs" to effectiveSilenceMs,
                "minimumMs" to minimumLengthMs,
            ),
        )
        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_LANGUAGE, Locale.KOREA.toLanguageTag())
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            putExtra(RecognizerIntent.EXTRA_PREFER_OFFLINE, true)
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 10)
            // EXTRA_SEGMENTED_SESSION 제거: 세그먼트 세션이 침묵마다 세션을 끊고
            // 재시작시키던 것이 끊김의 핵심 원인이었음. 침묵에도 한 세션을 길게 유지.
            putExtra(
                RecognizerIntent.EXTRA_SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS,
                effectiveSilenceMs,
            )
            putExtra(
                RecognizerIntent.EXTRA_SPEECH_INPUT_POSSIBLY_COMPLETE_SILENCE_LENGTH_MILLIS,
                effectiveSilenceMs,
            )
            putExtra(
                RecognizerIntent.EXTRA_SPEECH_INPUT_MINIMUM_LENGTH_MILLIS,
                minimumLengthMs,
            )
        }
        try {
            recognizer?.startListening(intent)
        } catch (error: Exception) {
            logPhase(
                "start_listening_failed",
                mapOf("attempt" to attempt, "error" to (error.message ?: error.javaClass.simpleName)),
            )
            invokeIfActive(
                "stalled",
                mapOf(
                    "sessionId" to sessionId,
                    "reason" to "start_failed",
                ),
            )
            restartSoon(recreateRecognizer = true, reason = "start_failed")
        }
    }

    private fun restartSoon(recreateRecognizer: Boolean = false, reason: String = "restart") {
        if (!listening || userRequestedStop) {
            return
        }
        restartAttempts += 1
        // 연속 "빈" 재시작(실제 발화 없이)만 카운트됨 (publishText에서 0 리셋).
        // 실제 발화가 있으면 리셋되므로 긴 받아쓰기도 무한 청취 가능.
        val maxAttempts = if (recreateRecognizer) 6 else 120
        if (restartAttempts > maxAttempts) {
            listening = false
            logPhase(
                "restart_exhausted",
                mapOf("reason" to reason, "attempts" to restartAttempts),
            )
            // 종료 상태 진입: 잔여 recognizer의 지연 콜백도 차단.
            invalidateCurrentAttempt()
            unmuteRecognitionSounds()
            invokeIfActive("error", mapOf("text" to latestPartialText, "sessionId" to sessionId))
            return
        }
        // 재시작 종류와 무관히 '즉시' 이전 attempt를 무효화/정리한다(신원 무효화가
        // cancel/destroy보다 선행). postDelayed에서는 항상 새 인스턴스로 arm하므로
        // 같은 인스턴스/같은 리스너 재사용 경로(recreate=false)는 더 이상 없다.
        invalidateCurrentAttempt()
        val generation = ++startGeneration
        // 재시작 gap 최소화: recognizer 재생성이 필요할 때만 짧게 지연, 그 외엔 즉시.
        // (기존 conversation 4.5초 지연이 발화 유실의 원인 → 제거)
        val restartDelay = if (recreateRecognizer) 250L else 60L
        lastRestartAtMs = SystemClock.elapsedRealtime()
        logPhase(
            "restarted",
            mapOf("reason" to reason, "recreate" to recreateRecognizer, "attempts" to restartAttempts),
        )
        invokeIfActive("restarted", mapOf("sessionId" to sessionId, "reason" to reason))
        activity.window.decorView.postDelayed({
            if (listening && !userRequestedStop && generation == startGeneration) {
                rearmFreshRecognizer()
                startListening(attempt = reason)
            }
        }, restartDelay)
    }

    private fun publishText(results: Bundle?, phase: String = "partial") {
        val text = results
            ?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
            ?.firstOrNull()
            ?.trim()
            .orEmpty()
        if (text.isNotEmpty()) {
            restartAttempts = 0
            latestPartialText = text
            logPhase(phase, mapOf("text" to text.take(80)))
            invokeIfActive("partial", mapOf("text" to text, "sessionId" to sessionId))
        }
    }

    private fun cancel() {
        listening = false
        startGeneration += 1
        stopSnapshotText = latestPartialText
        logPhase("cancel", mapOf("text" to latestPartialText.take(80)))
        // 좀비 recognizer 완전 정리 → 다음 start 시 ERROR_RECOGNIZER_BUSY 방지
        // epoch 무효화가 detach/cancel/destroy보다 먼저 실행된다.
        invalidateCurrentAttempt()
        unmuteRecognitionSounds()
        invokeIfActive("cancelled", mapOf("text" to latestPartialText, "sessionId" to sessionId))
    }

    fun dispose() {
        isDisposed = true
        listening = false
        startGeneration += 1
        logPhase("dispose")
        // epoch 무효화 선행 후 detach/cancel/destroy (지연 콜백 차단).
        invalidateCurrentAttempt()
        unmuteRecognitionSounds()
        channel.setMethodCallHandler(null)
    }

    override fun onReadyForSpeech(params: Bundle?) {
        logPhase("ready")
        invokeIfActive("ready", mapOf("sessionId" to sessionId))
    }
    override fun onBeginningOfSpeech() {
        logPhase("speech_start")
        invokeIfActive("speechStart", mapOf("sessionId" to sessionId))
    }
    override fun onRmsChanged(rmsdB: Float) = Unit
    override fun onBufferReceived(buffer: ByteArray?) = Unit
    override fun onEndOfSpeech() {
        // 침묵을 무시한다. 사용자가 말하다 잠깐 쉬어도 세션을 끊지 않는다.
        // (예전 12875b8 동작 복원 — 끊김의 근본 원인 제거)
        // 실제 종료는 silence 타임아웃 후 onResults 또는 사용자 완료(stop)에서만 처리.
        logPhase("end_of_speech_ignored")
    }
    override fun onEvent(eventType: Int, params: Bundle?) = Unit

    override fun onError(error: Int) {
        logPhase("error", mapOf("code" to error))
        if (userRequestedStop) {
            listening = false
            invokeIfActive("stopped", mapOf("text" to stopSnapshotText, "sessionId" to sessionId))
            return
        }
        when (error) {
            SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS -> {
                listening = false
                unmuteRecognitionSounds()
                invokeIfActive("error", mapOf(
                    "text" to latestPartialText,
                    "sessionId" to sessionId,
                    "reason" to "permission",
                ))
            }
            SpeechRecognizer.ERROR_AUDIO -> {
                restartSoon(recreateRecognizer = true, reason = "audio")
            }
            SpeechRecognizer.ERROR_RECOGNIZER_BUSY,
            SpeechRecognizer.ERROR_CLIENT -> {
                if (!warmupRetryUsed) {
                    warmupRetryUsed = true
                    restartSoon(recreateRecognizer = true, reason = "warmup")
                } else {
                    restartSoon(recreateRecognizer = true, reason = "busy")
                }
            }
            else -> {
                restartSoon(recreateRecognizer = false, reason = "generic")
            }
        }
    }

    override fun onResults(results: Bundle?) {
        logPhase("results", mapOf("conversation" to (listenMode == "conversation")))
        if (userRequestedStop) {
            listening = false
            invokeIfActive("stopped", mapOf("text" to stopSnapshotText, "sessionId" to sessionId))
            return
        }
        publishText(results, phase = "final")
        stopSnapshotText = latestPartialText
        // 결과 확정 시 즉시(gap 최소) 재시작해 끊김 없이 청취 지속.
        restartSoon(reason = "final")
    }

    // 세그먼트 세션 비활성화로 더 이상 호출되지 않지만, 인터페이스 충족용 안전 처리.
    override fun onSegmentResults(segmentResults: Bundle) {
        if (userRequestedStop) {
            return
        }
        publishText(segmentResults, phase = "segment")
    }

    override fun onEndOfSegmentedSession() {
        // 세그먼트 세션 미사용 — no-op.
        logPhase("segment_session_end_ignored")
    }

    override fun onPartialResults(partialResults: Bundle?) {
        if (userRequestedStop) {
            return
        }
        publishText(partialResults)
    }
}
