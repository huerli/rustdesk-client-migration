package com.carriez.flutter_hbb

import android.content.Context
import android.content.pm.ApplicationInfo
import android.content.pm.PackageInfo
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.os.Build
import org.json.JSONObject
import java.io.File
import java.util.zip.ZipFile

/** Only accept same-signer, same-application upgrades from the private update cache. */
internal class UpdatePackage(private val app: Context, private val root: File) {
    private val pm = app.packageManager
    private val installer = pm.packageInstaller

    @Suppress("DEPRECATION")
    private fun PackageInfo.code(): Long =
        if (Build.VERSION.SDK_INT >= 28) longVersionCode else versionCode.toLong()

    @Suppress("DEPRECATION")
    private fun PackageInfo.signers() = (if (Build.VERSION.SDK_INT >= 28) {
        signingInfo?.apkContentsSigners
    } else {
        signatures
    })?.toSet().orEmpty()

    @Suppress("DEPRECATION")
    fun inspect(info: JSONObject): File {
        val requested = info.getString("version")
        val file = File(info.getString("installer_path")).canonicalFile
        require(file.startsWith(root.canonicalFile) && file.isFile &&
            file.name.endsWith(".apk") && file.length() == info.getLong("size"))
        val flags = if (Build.VERSION.SDK_INT >= 28) {
            PackageManager.GET_SIGNING_CERTIFICATES
        } else {
            PackageManager.GET_SIGNATURES
        }
        val current = pm.getPackageInfo(app.packageName, flags)
        val next = requireNotNull(pm.getPackageArchiveInfo(file.path, flags))
        require(next.packageName == current.packageName && next.versionName == requested)
        require(next.code() > current.code())
        require(requireNotNull(next.applicationInfo).flags and ApplicationInfo.FLAG_DEBUGGABLE == 0)
        val trusted = current.signers()
        require(trusted.isNotEmpty() && next.signers() == trusted)
        val abi = when (info.getString("arch")) {
            "arm64" -> "arm64-v8a"
            "armv7" -> "armeabi-v7a"
            "x64" -> "x86_64"
            else -> throw IllegalArgumentException("Unsupported APK ABI")
        }
        ZipFile(file).use { zip ->
            for (lib in listOf("librustdesk.so", "libflutter.so", "libapp.so")) {
                require(zip.getEntry("lib/$abi/$lib") != null)
            }
        }
        return file
    }

    // The session is not committed until the Activity rechecks that it is safe
    // to leave the app. Never expose a file URI or a public download directory.
    fun stage(file: File, cancelled: () -> Boolean): Int {
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        params.setAppPackageName(app.packageName)
        params.setSize(file.length())
        if (Build.VERSION.SDK_INT >= 31) {
            params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_REQUIRED)
        }
        val id = installer.createSession(params)
        var complete = false
        try {
            installer.openSession(id).use { session ->
                session.openWrite("base.apk", 0, file.length()).use { out ->
                    file.inputStream().use { input ->
                        val buffer = ByteArray(128 * 1024)
                        while (true) {
                            check(!cancelled())
                            val count = input.read(buffer)
                            if (count < 0) break
                            out.write(buffer, 0, count)
                        }
                    }
                    session.fsync(out)
                }
            }
            complete = true
            return id
        } finally {
            if (!complete) installer.abandonSession(id)
        }
    }
}
