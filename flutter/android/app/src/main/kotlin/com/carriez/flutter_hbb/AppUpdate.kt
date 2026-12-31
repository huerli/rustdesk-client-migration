package com.carriez.flutter_hbb

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import androidx.lifecycle.Lifecycle
import ffi.FFI
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import kotlin.concurrent.thread

/** One foreground update flow for the main Activity. All file and network I/O
 * runs off the UI thread. Flutter never supplies a path, URL or installer Intent. */
internal class AppUpdate(activity: MainActivity) {
    companion object {
        private const val TAG = "AppUpdate"
        private const val ALLOW_INSTALL = 23819
        private var sequence = 0L
        private var owner: AppUpdate? = null
        private val main = Handler(Looper.getMainLooper())
    }

    /** This explicit, non-exported receiver is only targeted by PackageInstaller. */
    class ResultReceiver : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            owner?.installationResult(intent)
        }
    }

    private var host: MainActivity? = activity
    private val app = activity.applicationContext
    private val installer = app.packageManager.packageInstaller
    private val root = File(app.cacheDir, "toolbox-updates")
    private var reply: MethodChannel.Result? = null
    private var token = 0L
    private var sessionId = -1
    private var callback: PendingIntent? = null
    private var awaitingPermission = false
    @Volatile private var cancelled = false
    private val timeout = Runnable { abort("install_error") }

    private fun busy() = MainService.isReady || MainService.isStart || FFI.hasUpdateConflict()

    private fun allowed() = Build.VERSION.SDK_INT < 26 || app.packageManager.canRequestPackageInstalls()

    private fun inForeground() = host?.let {
        !it.isFinishing && !it.isDestroyed && it.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)
    } == true

    private fun state(status: String, detail: String? = null): JSONObject {
        val obj = JSONObject().put("status", status)
        if (!detail.isNullOrBlank()) obj.put("detail", detail.take(160))
        return obj
    }

    fun handle(call: MethodCall, result: MethodChannel.Result): Boolean {
        if (!call.method.startsWith("app_update_")) return false
        val action = call.method.removePrefix("app_update_")
        when (action) {
            "cancel" -> {
                if (owner === this && token > 0) {
                    cancelled = true
                    FFI.cancelUpdate(token)
                }
                result.success(true)
            }
            "state" -> result.success(state("idle").put("busy", busy()).put("allowed", allowed()).toString())
            "allow", "manage", "check", "download", "install", "cleanup" -> {
                if (owner != null) {
                    result.success(state("occupied").toString())
                    return true
                }
                owner = this
                reply = result
                try {
                    when {
                        action == "allow" && allowed() -> finish("allowed")
                        action == "allow" || action == "manage" -> requestPermission()
                        action == "install" && busy() -> finish("session")
                        action == "install" && !allowed() -> finish("permission")
                        else -> startWorker(action, call.arguments as? String ?: "")
                    }
                } catch (e: Exception) {
                    Log.w(TAG, "Cannot start update operation", e)
                    abort("unavailable")
                }
            }
            else -> result.notImplemented()
        }
        return true
    }

    @Suppress("DEPRECATION")
    private fun requestPermission() {
        if (Build.VERSION.SDK_INT < 26) return finish("allowed")
        val activity = host ?: return finish("cancelled")
        awaitingPermission = true
        activity.startActivityForResult(
            Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:" + app.packageName)),
            ALLOW_INSTALL
        )
    }

    fun onActivityResult(requestCode: Int): Boolean {
        if (requestCode != ALLOW_INSTALL || !awaitingPermission) return false
        finish(if (allowed()) "allowed" else "denied")
        return true
    }

    // Keep at most the current release for interrupted-download resume. Never
    // walk unrelated app cache directories. Explicit cancellation discards it.
    private fun prune(keep: String?) {
        root.listFiles()?.forEach { item ->
            if (item.name != keep && item.canonicalFile.parentFile == root.canonicalFile &&
                !item.deleteRecursively()) Log.w(TAG, "Could not retire an update cache entry")
        }
    }

    private fun startWorker(action: String, version: String) {
        cancelled = false
        token = ++sequence
        val id = token
        thread(name = "android-update") {
            var staged = -1
            var response = try {
                if (action == "cleanup" || action == "check") {
                    // A process kill before commit may leave a private session behind.
                    runCatching {
                        for (session in installer.mySessions) {
                            if (session.appPackageName == app.packageName && !session.isActive) {
                                abandon(session.sessionId)
                            }
                        }
                    }.onFailure { Log.w(TAG, "Cannot inspect old sessions", it) }
                }
                if (action == "cleanup") {
                    prune(null)
                    state("idle")
                } else {
                    val op = if (action == "install") "verify" else action
                    if (op == "download") prune(version)
                    val info = JSONObject(FFI.updateApp(op, root.absolutePath, version, id))
                    when (info.getString("status")) {
                        "available" -> prune(info.getString("latest_version"))
                        "up-to-date", "no_release", "invalid", "changed" -> prune(null)
                        "ready" -> {
                            val apk = UpdatePackage(app, root)
                            val file = try {
                                apk.inspect(info)
                            } catch (e: PackageCheckException) {
                                Log.w(TAG, "Rejected APK: ${e.reason}", e)
                                prune(null)
                                throw InvalidPackage(e.reason)
                            } catch (e: Exception) {
                                Log.w(TAG, "Rejected APK", e)
                                prune(null)
                                throw InvalidPackage(e.javaClass.simpleName)
                            }
                            if (!cancelled && action == "install") staged = apk.stage(file) { cancelled }
                            info.remove("installer_path")
                        }
                    }
                    info
                }
            } catch (e: InvalidPackage) {
                state("invalid", e.reason)
            } catch (e: Exception) {
                Log.w(TAG, "Update operation failed", e)
                state(if (action == "install") "install_error" else "error", e.javaClass.simpleName)
            }
            if (cancelled) {
                if (action == "download") runCatching { prune(null) }.onFailure {
                    Log.w(TAG, "Could not discard download", it)
                }
                response = state("cancelled")
            }
            main.post {
                token = 0
                sessionId = staged
                if (host == null || cancelled) abort("cancelled")
                else if (staged >= 0) commit()
                else finish(response)
            }
        }
    }

    private class InvalidPackage(val reason: String) : Exception(reason)

    private fun commit() {
        if (!inForeground()) return abort("cancelled")
        if (busy()) return abort("session")
        if (!allowed()) return abort("permission")
        try {
            val intent = Intent(app, ResultReceiver::class.java).setAction(app.packageName + ".UPDATE_RESULT")
            // PackageInstaller fills in EXTRA_STATUS and the system confirmation Intent.
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
            val pending = PendingIntent.getBroadcast(app, sessionId, intent, flags)
            callback = pending
            installer.openSession(sessionId).use { it.commit(pending.intentSender) }
            main.postDelayed(timeout, 5 * 60_000L)
        } catch (e: Exception) {
            Log.w(TAG, "Cannot commit APK", e)
            abort("install_error")
        }
    }

    @Suppress("DEPRECATION")
    private fun installationResult(intent: Intent) {
        if (sessionId < 0 || intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, -1) != sessionId) return
        val installStatus = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
        val statusMsg = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)?.trim()
        when (installStatus) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                val confirmation = intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT)
                    ?: return abort("install_error")
                if (busy()) return abort("session")
                if (!inForeground()) return abort("cancelled")
                try {
                    host?.startActivity(confirmation)
                } catch (e: Exception) {
                    Log.w(TAG, "Cannot display system confirmation", e)
                    abort("install_error")
                }
            }
            PackageInstaller.STATUS_SUCCESS -> finish("installed")
            PackageInstaller.STATUS_FAILURE_ABORTED -> finish("cancelled")
            PackageInstaller.STATUS_FAILURE_INVALID,
            PackageInstaller.STATUS_FAILURE_CONFLICT -> {
                val detail = listOfNotNull("installer:$installStatus", statusMsg?.takeIf { it.isNotEmpty() }).joinToString(" ")
                Log.w(TAG, "PackageInstaller rejected APK: $detail")
                finish(state("invalid", detail))
            }
            else -> {
                val detail = listOfNotNull("installer:$installStatus", statusMsg?.takeIf { it.isNotEmpty() }).joinToString(" ")
                Log.w(TAG, "PackageInstaller failed: $detail")
                finish(state("install_error", detail))
            }
        }
    }

    private fun abandon(id: Int) {
        try {
            installer.abandonSession(id)
        } catch (e: Exception) {
            Log.w(TAG, "Installer session already closed", e)
        }
    }

    private fun abort(status: String) {
        if (sessionId >= 0) abandon(sessionId)
        finish(status)
    }

    private fun finish(status: String) = finish(state(status))

    private fun finish(response: JSONObject) {
        main.removeCallbacks(timeout)
        callback?.cancel()
        callback = null
        sessionId = -1
        awaitingPermission = false
        if (owner === this) owner = null
        val result = reply
        reply = null
        result?.success(response.toString())
    }

    fun dispose() {
        host = null
        reply = null
        if (owner !== this) return
        if (token > 0) {
            cancelled = true
            FFI.cancelUpdate(token)
        } else {
            abort("cancelled")
        }
    }
}
